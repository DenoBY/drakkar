import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Flows of the format before, taken over as the store reads them")
struct ClaudeOldFlowsTests {
    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Fixtures/OldFlows", directoryHint: .isDirectory)

    private struct Support {
        let temp: TempFolder
        var flows: URL { temp.url.appending(path: "flows", directoryHint: .isDirectory) }
        var history: URL { temp.url.appending(path: "flow-history", directoryHint: .isDirectory) }

        init() throws {
            temp = try TempFolder()
            _ = try temp.folder("flows")
        }

        func store() -> FileFlowStore {
            FileFlowStore(
                folder: AppSupportFolder(url: temp.url),
                watcher: FakeFileWatcher(),
                oldFlows: ClaudeOldFlows()
            )
        }

        func textsByPath(in folder: URL) -> [String: String] {
            var texts: [String: String] = [:]
            let base = folder.path(percentEncoded: false)
            for case let path as String in FileManager.default.enumerator(atPath: base) ?? .init() {
                let full = folder.appending(path: path).path(percentEncoded: false)
                if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: full) {
                    texts[path] = "→ \(target)"
                } else if let data = FileManager.default.contents(atPath: full) {
                    let executableMark = FileManager.default.isExecutableFile(atPath: full) ? "x " : ""
                    texts[path] = executableMark + (String(bytes: data, encoding: .utf8) ?? "")
                }
            }
            return texts
        }

        func write(_ files: [String: String], to flow: String) throws {
            for (path, text) in files { try temp.write(text, to: "flows/\(flow)/\(path)") }
        }

        func names(in folder: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
        }
    }

    private static func line(_ header: [String], _ body: String = "x") -> String {
        "---\n" + header.joined(separator: "\n") + "\n---\n\n\(body)\n"
    }

    // MARK: - The user's flow

    @Test(
        "The flow Default comes over whole: every line on, planning in claude/ with its hooks, the texts as they were"
    )
    func defaultFlow() async throws {
        let support = try Support()
        let folder = support.flows.appending(path: "default")
        try FileManager.default.copyItem(at: Self.fixtures.appending(path: "default"), to: folder)
        let before = support.textsByPath(in: folder)
        let snapshot = await support.store().load()
        let flow = try #require(snapshot.flow("default"))

        #expect(snapshot.issues.isEmpty, "\(snapshot.issues)")
        #expect(
            flow.lines.map(\.id) == [
                "rules/derzi-osnovnoj-kontekst-cistym.md", "claude/skills/plan",
                "claude/rules/plan-mode-cerez-skill-plana.md", "claude/hooks/tol-ko-plan-vo-vrema-planirovania",
                "claude/hooks/snat-otmetku-planirovania-pri-vyhode-iz-sessii", "rules/kommentarii-v-kode.md",
                "skills/commit", "claude/hooks/bez-lisnih-kommentariev",
            ]
        )
        #expect(flow.lines.allSatisfy(flow.isActive) && flow.lines.allSatisfy { $0.lost == nil })
        #expect(flow.groups.map(\.name) == ["Планирование"])
        #expect(flow.lines.filter { $0.group == "planning" }.map(\.kind) == [.skill, .rule, .hook, .hook])
        #expect(flow.line("claude/hooks/bez-lisnih-kommentariev")?.title == "No needless comments")
        let hooks = flow.lines.filter { $0.kind == .hook }.map(\.id)
        #expect(snapshot.awaitingApproval.map(\.line).sorted() == hooks.sorted())

        let after = support.textsByPath(in: folder)
        let plan = try #require(before["planning/plan/SKILL.md"]?.components(separatedBy: "\n---\n").last)
        #expect(after["claude/skills/plan/SKILL.md"]?.hasSuffix(plan) == true)
        #expect(after["claude/skills/plan/SKILL.md"]?.hasPrefix("---\nname: plan\ndescription: \"Только по") == true)
        #expect(after["claude/skills/plan/critic-code.md"] == before["planning/plan/critic-code.md"])
        let script = try #require(before["bez-lisnih-kommentariev.md"]?.firstRange(of: "#!/usr/bin/python3"))
        let check = try #require(before["bez-lisnih-kommentariev.md"]?[script.lowerBound...])
        #expect(after["claude/hooks/bez-lisnih-kommentariev/check.py"] == "x " + check)
        #expect(after["rules/kommentarii-v-kode.md"]?.hasPrefix("- Default: write no comments.") == true)

        let history = support.history.appending(path: "default")
        let kept = try #require(try support.names(in: history).first { $0.hasPrefix(".folder-") })
        #expect(support.textsByPath(in: history.appending(path: kept)) == before)
        #expect(await support.store().load().flows == snapshot.flows)
        #expect(support.textsByPath(in: folder) == after)
        #expect(try support.names(in: support.flows) == ["default"])
    }

    @Test("Its hooks are Claude Code's: the events, matchers and time limits the lines had")
    func defaultHooks() async throws {
        let support = try Support()
        try FileManager.default.copyItem(
            at: Self.fixtures.appending(path: "default"),
            to: support.flows.appending(path: "default")
        )
        let flow = try #require(await support.store().load().flow("default"))
        let comments = try #require(flow.line("claude/hooks/bez-lisnih-kommentariev"))
        let groups = try #require(try FlowFile.hooks(in: comments.text).events["PreToolUse"]?.arrayValue)
        #expect(groups.map { $0["matcher"]?.stringValue } == ["Edit|Write|MultiEdit", "Bash", "Bash"])
        let handlers = groups.compactMap { $0["hooks"]?.arrayValue?.first }
        #expect(handlers.map { $0["if"]?.stringValue } == [nil, "Bash(git commit *)", "Bash(git -C * commit *)"])
        #expect(handlers.allSatisfy { $0["timeout"] == 30 && $0["onFailure"] == "block" })
        let ending = try #require(flow.lines.first { $0.id.contains("snat-otmetku") })
        #expect(try FlowFile.hooks(in: ending.text).events["SessionEnd"]?.arrayValue?.first?["matcher"] == nil)
        #expect(ending.files.isEmpty && ending.text.contains("drakkar-planning-$s"))
    }

    // MARK: - Every kind

    @Test("Each kind has its place; what no agent has comes over off with what is lost")
    func kinds() async throws {
        let support = try Support()
        let edits = ["kind: tool-check", "timing: before", "tools: Edit", "action: command"]
        try support.write(
            [
                "flow.json": #"{"lines": ["b", "a"], "name": "Work", "future": 1, "sets": [{"id": "s", "name": "S"}]}"#,
                "a.md": Self.line(["kind: rule", "title: A", "about: Says"], "Be brief."),
                "b.md": Self.line(["kind: rule-when-fits", "when: The database"], "Add a migration."),
                "reviewer.md": Self.line(["kind: role", "call-it-for: Reviews", "model: opus", "set: s"], "Look."),
                "built.md": Self.line(["kind: role-done", "role: reviewer"], "make"),
                "in-set.md": Self.line(["kind: rule", "set: s"], "With the reviewer."),
                "branch.md": Self.line(["kind: message-command"], "git branch"),
                "changed.md": Self.line(["kind: finish-check", "action: command", "condition: files-changed"], "make"),
                "hand.md": Self.line(["kind: finish-check", "action: hand-to", "role: reviewer"], "Review it."),
                "once.md": Self.line(edits + ["block: once"]),
                "team.md": "---\nkind: plugin\nplugin: team-conventions\n---\n",
                "broken.md": "---\nkind: nonsense\n---\n\nMy text.\n",
                "loads.md": Self.line(["kind: skill", "when: x"], "!`git log`"),
                "notes/mine.txt": "mine",
                ".gitignore": "*.log",
            ],
            to: "work"
        )
        let snapshot = await support.store().load()
        let flow = try #require(snapshot.flow("work"))
        #expect(flow.lines.prefix(2).map(\.id) == ["skills/b", "rules/a.md"])
        #expect(flow.line("rules/a.md")?.text == "Be brief.\n" && flow.line("rules/a.md")?.about == "Says")
        #expect(
            flow.line("claude/agents/reviewer.md")?.text
                == "---\nname: reviewer\ndescription: \"Reviews\"\nmodel: opus\ntools: Read, Grep, Glob, WebFetch, "
                + "WebSearch\n---\n\nLook.\n"
        )
        #expect(flow.line("claude/rules/in-set.md")?.group == "s" && flow.line("claude/hooks/built")?.group == "s")
        #expect(flow.line("claude/hooks/built")?.text.contains("^drakkar:reviewer$") == true)
        #expect(flow.line("claude/skills/loads") != nil)

        let lost = Dictionary(uniqueKeysWithValues: flow.lines.compactMap { line in line.lost.map { (line.id, $0) } })
        #expect(
            lost == [
                "claude/hooks/changed": .filesChanged, "claude/hooks/hand": .handTo, "claude/hooks/once": .blockOnce,
                "claude/rules/team.md": .plugin, "claude/rules/broken.md": .unreadable,
            ]
        )
        #expect(flow.lines.allSatisfy { $0.enabled == ($0.lost == nil) })
        #expect(flow.line("claude/rules/broken.md")?.text.contains("My text.") == true)
        let reminder = try #require(flow.line("claude/hooks/hand")?.file("reminder.json")?.data)
        #expect(String(bytes: reminder, encoding: .utf8)?.contains("drakkar:reviewer subagent: Review it.") == true)

        let files = support.textsByPath(in: support.flows.appending(path: "work"))
        #expect(files["notes/mine.txt"] == "mine" && files[".gitignore"] == "*.log")
        #expect(files["flow.json"]?.contains(#""future" : 1"#) == true)
    }

    @Test("A linked skill folder is a link to the same place, nothing in it written; without a description it says so")
    func linkedSkill() async throws {
        let support = try Support()
        let own = try support.temp.folder("dotfiles/review")
        let text = Self.line(["kind: skill", "when: Reviewing"], "Look.")
        try Data(text.utf8).write(to: own.appending(path: "SKILL.md"))
        try support.write(["flow.json": #"{"lines": ["review"], "name": "W"}"#], to: "w")
        try FileManager.default.createSymbolicLink(
            atPath: support.flows.appending(path: "w/review").path,
            withDestinationPath: "../../dotfiles/review"
        )
        let snapshot = await support.store().load()
        let line = try #require(snapshot.flow("w")?.lines.first)
        #expect(line.place.name == "review" && line.text == text)
        let link = support.flows.appending(path: "w/\(line.id)").path
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: link)
        #expect(URL(filePath: target).resolvingSymlinksInPath().path == own.resolvingSymlinksInPath().path)
        #expect(try String(contentsOf: own.appending(path: "SKILL.md"), encoding: .utf8) == text)
        #expect(snapshot.issues.contains { $0.message.hasPrefix("no description") })
    }

    @Test("The hidden files and links of a skill's folder stay in the history, and the line names them until dismissed")
    func leftBehind() async throws {
        let support = try Support()
        try support.write(
            [
                "flow.json": #"{"lines": ["review"], "name": "W"}"#,
                "review/SKILL.md": Self.line(["kind: skill", "when: Reviewing"]),
                "review/.env": "KEY=1", "review/.git/config": "x", "review/.DS_Store": "x", "review/list.md": "list",
            ],
            to: "w"
        )
        try FileManager.default.createSymbolicLink(
            atPath: support.flows.appending(path: "w/review/notes").path,
            withDestinationPath: "/tmp"
        )
        let store = support.store()
        var line = try #require(await store.load().flow("w")?.lines.first)
        #expect(line.leftBehind == [".env", ".git/", "notes (a link)"])
        line.title = "Review"
        try await store.saveLine(line, in: "w", approvedByUser: false)
        #expect(await support.store().load().flow("w")?.lines.first?.leftBehind?.count == 3)
        line.leftBehind = nil
        try await store.saveLine(line, in: "w", approvedByUser: false)
        #expect(await support.store().load().flow("w")?.lines.first?.leftBehind == nil)
    }

    // MARK: - Safety

    @Test(
        "A flow of today's format without a version is not taken over, whatever of the user's own is beside its lines",
        arguments: [#"{"name": "W", "items": []}"#, #"{"name": "W"}"#, nil]
    )
    func handWritten(manifest: String?) async throws {
        let support = try Support()
        let header = "---\nname: x\ndescription: x\n---\nText."
        var files = ["rules/tone.md": "Be brief.", "notes.md": header, "mine/SKILL.md": header]
        files["flow.json"] = manifest
        try support.write(files, to: "w")
        let flow = try #require(await support.store().load().flow("w"))
        #expect(flow.lines.map(\.id) == ["rules/tone.md"])
        #expect(support.textsByPath(in: support.flows.appending(path: "w")) == files)
    }

    @Test("A flow.json that does not read keeps the old folder as it is, and says to fix it")
    func brokenManifest() async throws {
        let support = try Support()
        try support.write(["flow.json": "{oops", "a.md": Self.line(["kind: rule"])], to: "w")
        let folder = support.flows.appending(path: "w")
        let before = support.textsByPath(in: folder)
        let store = support.store()
        let snapshot = await store.load()
        #expect(snapshot.issues.first?.message.contains("fix it first") == true)
        await #expect(throws: FlowStoreError.brokenManifest(flow: "w")) { try await store.renameFlow("w", to: "X") }
        #expect(support.textsByPath(in: folder) == before)
    }

    @Test("When the new folder can't be written the old one stays, and its lines work from it until it can")
    func writeFails() async throws {
        let support = try Support()
        try support.write(["flow.json": #"{"lines": ["a"], "name": "W"}"#, "a.md": Self.line(["kind: rule"])], to: "w")
        let folder = support.flows.appending(path: "w")
        let before = support.textsByPath(in: folder)
        #expect(chmod(support.flows.path, 0o555) == 0)
        let snapshot = await support.store().load()
        #expect(chmod(support.flows.path, 0o755) == 0)
        #expect(snapshot.flow("w")?.lines.map(\.id) == ["rules/a.md"])
        #expect(snapshot.issues.first?.message.contains("could not be written over") == true)
        #expect(support.textsByPath(in: folder) == before)
        #expect(await support.store().load().issues.isEmpty)
    }

    @Test("What a crash left hidden is put away: a half-written folder, the old one after the swap, the only copy")
    func leftovers() async throws {
        let support = try Support()
        try support.write(
            ["flow.json": #"{"lines": ["a"], "name": "One"}"#, "a.md": Self.line(["kind: rule"])],
            to: "one"
        )
        try support.write(["rules/a.md": "half"], to: ".one.converting")
        try support.write(["flow.json": #"{"version": 2, "name": "Two"}"#, "rules/a.md": "new"], to: "two")
        try support.write(["a.md": Self.line(["kind: rule"], "old")], to: ".two.converting")
        try support.write(
            ["flow.json": #"{"version": 2, "name": "Three"}"#, "rules/a.md": "only"],
            to: ".three.converting"
        )
        let snapshot = await support.store().load()
        #expect(snapshot.flow("one")?.line("rules/a.md")?.text == "x\n")
        #expect(snapshot.flow("two")?.line("rules/a.md")?.text == "new")
        #expect(snapshot.flow("three")?.line("rules/a.md")?.text == "only")
        #expect(try support.names(in: support.flows) == ["one", "three", "two"])
        let kept = support.textsByPath(in: support.history.appending(path: "two"))
        #expect(kept.values.contains { $0.contains("old") })
    }

    // MARK: - What stays outside the folder

    @Test("History shows the earlier texts as the files they became, a check's command apart, with who wrote them")
    func history() async throws {
        let support = try Support()
        let header = ["kind: tool-check", "timing: before", "tools: Edit", "action: command"]
        try support.write(
            ["flow.json": #"{"lines": ["gate"], "name": "W"}"#, "gate.md": Self.line(header, "three")],
            to: "w"
        )
        try support.temp.write(Self.line(header, "one"), to: "flow-history/w/gate/20260101-000000-000.md")
        try support.temp.write(Self.line(header, "two"), to: "flow-history/w/gate/20260102-000000-000.md")
        try support.temp.write("no longer reads", to: "flow-history/w/gate/20260103-000000-000.md")
        try support.temp.write(
            #"{"version": 1, "versions": {"20260102-000000-000": "claude"}}"#,
            to: "flow-history/w/gate/.authors.json"
        )
        let store = support.store()
        _ = await store.load()
        let scripts = await store.history(ofFile: "check.sh", line: "claude/hooks/gate", in: "w")
        #expect(scripts.map(\.text) == ["two\n", "one\n"])
        #expect(scripts.first?.changedBy == .agent(.claude))
        #expect(await store.history(of: "claude/hooks/gate", in: "w").count == 1)
    }

    @Test("Requests of the format before are gone: a changed line stays as it was, one an agent added comes over off")
    func requests() async throws {
        let support = try Support()
        try support.write(
            [
                "flow.json": #"{"lines": ["a", "b"], "name": "W"}"#, "a.md": Self.line(["kind: rule"], "User's."),
                "b.md": Self.line(["kind: rule"], "Agent's."),
            ],
            to: "w"
        )
        let request = { (line: String, kind: String) in
            #"{"id": "\#(UUID().uuidString)", "change": {"flow": "w", "line": "\#(line)", "kind": {\#(kind)}}}"#
        }
        let requests = [request("a", #""save": {"_0": {}}"#), request("b", #""add": {"_0": {}}"#)]
        try support.temp.write(
            #"{"version": 1, "requests": [\#(requests.joined(separator: ", "))]}"#,
            to: "flow-requests.json"
        )
        let snapshot = await support.store().load()
        let flow = try #require(snapshot.flow("w"))
        #expect(snapshot.requests.isEmpty && snapshot.awaitingApproval.isEmpty)
        #expect(flow.line("rules/a.md")?.enabled == true && flow.line("rules/a.md")?.lost == nil)
        #expect(flow.line("rules/b.md")?.enabled == false && flow.line("rules/b.md")?.lost == .unanswered)
    }

    @Test("Turning a line on takes it as it is: what was lost is no longer told")
    func turnedOn() async throws {
        let support = try Support()
        let check = Self.line(["kind: tool-check", "timing: before", "tools: Edit", "action: command", "block: once"])
        try support.write(["flow.json": #"{"lines": ["once"], "name": "W"}"#, "once.md": check], to: "w")
        let store = support.store()
        var line = try #require(await store.load().flow("w")?.lines.first)
        #expect(line.lost == .blockOnce)
        line.enabled = true
        try await store.saveLine(line, in: "w", approvedByUser: false)
        #expect(await store.load().flow("w")?.lines.first?.lost == nil)
        #expect(await support.store().load().flow("w")?.lines.first?.lost == nil)
    }
}
