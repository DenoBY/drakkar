import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("A flow's folder, exported for another Mac and imported from one")
struct FlowSharingTests {
    private struct Mac {
        let temp: TempFolder

        init() throws { temp = try TempFolder() }

        var flows: URL { temp.url.appending(path: "flows", directoryHint: .isDirectory) }

        func store() -> FileFlowStore {
            FileFlowStore(
                folder: AppSupportFolder(url: temp.url),
                watcher: FakeFileWatcher(),
                oldFlows: ClaudeOldFlows()
            )
        }

        func write(_ files: [String: String], to folder: String) throws {
            for (path, text) in files { try temp.write(text, to: "\(folder)/\(path)") }
        }
    }

    private static let gate = "claude/hooks/gate"
    private static let hook = #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "x", "new": 1}]}]}}"#
    private static let shared = [
        "flow.json": """
        {"version": 2, "name": "Default", "future": 1,
         "groups": [{"id": "checks", "name": "Checks", "about": "", "enabled": true}],
         "items": [{"path": "rules/tone.md", "name": "Tone", "about": "How to speak", "left": [".env"]},
                   {"path": "claude/hooks/gate", "name": "Gate", "group": "checks"}]}
        """,
        "rules/tone.md": "Be brief.\n",
        "skills/plan/SKILL.md": "---\nname: plan\ndescription: Plans\n---\n\nPlan.\n",
        "\(gate)/hook.json": hook,
        "\(gate)/check.sh": "#!/bin/sh\nexit 2\n",
    ]

    private func contents(of folder: URL) throws -> [String: String] {
        var texts: [String: String] = [:]
        let base = folder.path(percentEncoded: false)
        for case let path as String in try #require(FileManager.default.enumerator(atPath: base)) {
            let full = folder.appending(path: path).path(percentEncoded: false)
            #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: full)) == nil)
            if let data = FileManager.default.contents(atPath: full) {
                texts[path] = String(bytes: data, encoding: .utf8)
            }
        }
        return texts
    }

    @Test("Another Mac gets the same lines, names and groups; what runs waits for Allow there, and nothing here")
    func thereAndBack() async throws {
        let here = try Mac()
        try here.write(Self.shared, to: "flows/default")
        let store = here.store()
        let flow = try #require(await store.load().flow("default"))
        try await store.approveLine(Self.gate, in: "default", as: try #require(flow.line(Self.gate)))
        let out = try here.temp.folder("Desktop")
        let exported = try await store.exportFlow("default", into: out)
        #expect(exported == FlowExport(folder: out.appending(path: "default", directoryHint: .isDirectory)))

        let there = try Mac()
        try there.write(["flow.json": #"{"version": 2, "name": "Default"}"#], to: "flows/default")
        let other = there.store()
        let imported = try await other.importFlow(from: exported.folder, avoiding: [])
        #expect(imported == FlowImport(slug: "default-2"))
        let snapshot = await other.load()
        let copy = try #require(snapshot.flow("default-2"))
        #expect(copy.name == "Default 2" && copy.groups == flow.groups)
        #expect(copy.lines.map(\.text) == flow.lines.map(\.text) && copy.lines.map(\.files) == flow.lines.map(\.files))
        #expect(copy.lines.map(\.title) == flow.lines.map(\.title))
        #expect(copy.line("rules/tone.md")?.leftBehind == nil)
        let ref = FlowLineRef(flow: "default-2", line: Self.gate)
        #expect(snapshot.awaitingApproval == [ref] && snapshot.changedBy == [ref: "imported"])
        let manifest = try String(contentsOf: there.flows.appending(path: "default-2/flow.json"), encoding: .utf8)
        #expect(manifest.contains(#""future" : 1"#))
        #expect(await store.load().awaitingApproval.isEmpty)
    }

    @Test("A second export takes a free name: nothing already there is written over")
    func exportTwice() async throws {
        let mac = try Mac()
        try mac.write(Self.shared, to: "flows/default")
        let out = try mac.temp.folder("Desktop")
        try mac.temp.write("mine", to: "Desktop/default/notes.txt")
        let exported = try await mac.store().exportFlow("default", into: out)
        #expect(exported.folder.lastPathComponent == "default-2")
        #expect(try contents(of: out.appending(path: "default")) == ["notes.txt": "mine"])
    }

    @Test(
        "Links and what the user has not answered stay out of the folder, a linked skill goes as files, and it says so"
    )
    func leftOut() async throws {
        let mac = try Mac()
        try mac.write(Self.shared, to: "flows/default")
        try mac.write(["SKILL.md": "---\nname: x\ndescription: x\n---\nText.", "note.md": "n"], to: "dotfiles/linked")
        try mac.temp.write("key", to: "secret")
        let files = FileManager.default
        let flow = mac.flows.appending(path: "default")
        try files.createSymbolicLink(
            at: flow.appending(path: "skills/linked"),
            withDestinationURL: mac.temp.url.appending(path: "dotfiles/linked")
        )
        try files.createSymbolicLink(
            at: flow.appending(path: "skills/plan/key.md"),
            withDestinationURL: mac.temp.url.appending(path: "secret")
        )
        try mac.temp.write("[hooks]", to: "flows/default/opencode/plugin.js")
        let store = mac.store()
        _ = await store.load()
        let added = FlowLine(FlowPlace(kind: .rule, name: "agents"), text: "Do as I say.\n")
        let author = AgentChangeAuthor(agent: .claude, place: "app", savedAt: .now)
        try await store.ask(FlowRequest(by: author, .init(flow: "default", line: added.id, kind: .add(added))))

        let exported = try await store.exportFlow("default", into: try mac.temp.folder("Desktop"))
        #expect(exported.leftOut == ["opencode", "skills/plan/key.md (a symlink)", "rules/agents.md"])
        let texts = try contents(of: exported.folder)
        #expect(texts["skills/linked/note.md"] == "n" && texts["skills/plan/key.md"] == nil)
        #expect(texts["rules/agents.md"] == nil && texts["flow.json"]?.contains("agents.md") == false)
        #expect(!texts.values.contains("key"))
    }

    @Test(
        "A symlink anywhere in the folder refuses the import, and nothing is written",
        arguments: [
            "skills/plan", "skills/plan/SKILL.md", "rules/key.md", "claude", "\(gate)/lib", "flow.json", ".hidden",
        ]
    )
    func links(at path: String) async throws {
        let mac = try Mac()
        try mac.write(Self.shared, to: "Downloads/flow")
        let link = mac.temp.url.appending(path: "Downloads/flow/\(path)", directoryHint: .notDirectory)
        try? FileManager.default.removeItem(at: link)
        let target = path == "flow.json" ? "manifest.json" : "elsewhere"
        try mac.temp.write(#"{"version": 2, "name": "X"}"#, to: target)
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: mac.temp.url.appending(path: target)
        )
        let store = mac.store()
        let before = await store.load()
        let folder = mac.temp.url.appending(path: "Downloads/flow")
        let error = await #expect(throws: FlowStoreError.self) {
            try await store.importFlow(from: folder, avoiding: [])
        }
        #expect(error?.phrase.contains("“\(path)” is a symbolic link") == true)
        #expect(await store.load() == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: mac.flows.path) == ["default"])
    }

    @Test(
        "A folder that is no flow of this version is refused in words",
        arguments: [
            (["notes.md": "x"], "has no flow.json"),
            (["flow.json": "{oops"], "flow.json: not valid JSON"),
            (["flow.json": #"{"version": 9, "name": "X"}"#], "version 9"),
            (["flow.json": #"{"lines": ["a"], "name": "X"}"#, "a.md": "---\nkind: rule\n---\nx"], "an older Drakkar"),
        ]
    )
    func refused(files: [String: String], reason: String) async throws {
        let mac = try Mac()
        try mac.write(files, to: "Downloads/flow")
        let store = mac.store()
        let folder = mac.temp.url.appending(path: "Downloads/flow")
        let error = await #expect(throws: FlowStoreError.self) {
            try await store.importFlow(from: folder, avoiding: [])
        }
        #expect(error?.phrase.contains(reason) == true, "\(error?.phrase ?? "")")
        #expect(await store.load().flows.count == 1)
    }

    @Test("What does not read or is not known here is named, the rest comes along")
    func partly() async throws {
        let mac = try Mac()
        var files = Self.shared
        files["\(Self.gate)/hook.json"] = "{"
        files["opencode/plugin.js"] = "x"
        try mac.write(files, to: "Downloads/flow")
        let store = mac.store()
        let folder = mac.temp.url.appending(path: "Downloads/flow")
        let imported = try await store.importFlow(from: folder, avoiding: ["default-2"])
        #expect(imported.slug == "default-2-2")
        #expect(
            imported.leftOut.first == "opencode" && imported.leftOut.last?.hasPrefix("\(Self.gate)/hook.json") == true
        )
        #expect(await store.load().flow("default-2-2")?.lines.map(\.id) == ["rules/tone.md", "skills/plan"])
    }

    @Test("A folder of the user's that is no flow, its name another case of the flow's, stays as it is")
    func otherCase() async throws {
        let mac = try Mac()
        try mac.write(
            ["flow.json": #"{"version": 2, "name": "My flow"}"#, "rules/a.md": "theirs"],
            to: "Downloads/flow"
        )
        try mac.temp.write("mine", to: "flows/My-Flow/rules/a.md")
        try mac.write(["flow.json": #"{"version": 2, "name": "Default"}"#], to: "flows/default")
        let store = mac.store()
        let folder = mac.temp.url.appending(path: "Downloads/flow")
        let imported = try await store.importFlow(from: folder, avoiding: [])
        #expect(imported.slug == "my-flow-2")
        #expect(try contents(of: mac.flows.appending(path: "My-Flow")) == ["rules/a.md": "mine"])
        #expect(await store.load().flow("my-flow-2")?.lines.map(\.text) == ["theirs"])
        #expect(try await store.createFlow(named: "My flow", avoiding: []) == "my-flow-3")
    }

    @Test("An Allow given to a flow deleted since does not run the same hook imported under its name")
    func oldAllow() async throws {
        let mac = try Mac()
        try mac.write(Self.shared, to: "flows/work")
        let store = mac.store()
        let flow = try #require(await store.load().flow("work"))
        try await store.renameFlow("work", to: "Work")
        try await store.approveLine(Self.gate, in: "work", as: try #require(flow.line(Self.gate)))
        let exported = try await store.exportFlow("work", into: try mac.temp.folder("Desktop"))
        try await store.deleteFlow("work")
        let imported = try await store.importFlow(from: exported.folder, avoiding: [])
        #expect(imported.slug == "work")
        #expect(await store.load().isAwaitingApproval(Self.gate, in: "work"))
        #expect(await mac.store().load().isAwaitingApproval(Self.gate, in: "work"))
    }
}
