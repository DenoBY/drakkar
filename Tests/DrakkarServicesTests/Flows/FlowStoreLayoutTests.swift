import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// A temporary Application Support folder with the flows written by hand, and stores on it.
private struct LayoutFixture {
    let temp: TempFolder
    let watcher = FakeFileWatcher()

    init() throws {
        temp = try TempFolder()
    }

    /// A store on the folder, as at a new launch.
    func store() -> FileFlowStore {
        FileFlowStore(folder: AppSupportFolder(url: temp.url), watcher: watcher, oldFlows: nil)
    }

    func url(_ path: String) -> URL {
        temp.url.appending(path: "flows/\(path)", directoryHint: .notDirectory)
    }

    func text(_ path: String) -> String? {
        (try? Data(contentsOf: url(path))).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Whether something is at `path`, a symlink that leads nowhere too.
    func exists(_ path: String) -> Bool {
        FlowLayout.exists(url(path))
    }

    /// Writes `text` at `path` inside `flows/`.
    func write(_ text: String, _ path: String) throws {
        try temp.write(text, to: "flows/\(path)")
    }

    /// Writes `flow.json` of the default flow, saying of `lines` what they are.
    func writeManifest(_ lines: [FlowLine], groups: [FlowGroup] = []) throws {
        let manifest = Flow(slug: "default", name: "Default", lines: lines, groups: groups).manifest
        try write(String(bytes: FlowFile.serialize(manifest), encoding: .utf8) ?? "", "default/flow.json")
    }

    /// Makes `path` inside `flows/` a symlink to `target` in the temporary folder.
    func link(_ path: String, to target: String) throws {
        let link = url(path)
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: PathKey.plain(link),
            withDestinationPath: PathKey.plain(temp.url.appending(path: target))
        )
    }

    /// Tells the store that `path` inside `flows/` changed.
    func touch(_ path: String) {
        watcher.send([FileEvent(path: url(path).path(percentEncoded: false), flags: .modified)])
    }

    /// The folder of a deleted flow, whole, in its history.
    func keptFlow(_ flow: String) throws -> URL {
        let history = temp.url.appending(path: "flow-history/\(flow)", directoryHint: .isDirectory)
        let kept = try FileManager.default.contentsOfDirectory(atPath: PathKey.plain(history))
            .filter { $0.hasPrefix(".folder-") }
        #expect(kept.count == 1)
        return history.appending(path: try #require(kept.first), directoryHint: .isDirectory)
    }

    /// Every file under `folder` by relative path, with its bytes and whether it is executable.
    static func tree(_ folder: URL) -> [String: String] {
        var files: [String: String] = [:]
        let base = folder.path(percentEncoded: false)
        let enumerator = FileManager.default.enumerator(atPath: base)
        while let path = enumerator?.nextObject() as? String {
            let full = folder.appending(path: path).path(percentEncoded: false)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: full, isDirectory: &isFolder), !isFolder.boolValue else {
                continue
            }
            let mode = (try? FileManager.default.attributesOfItem(atPath: full)[.posixPermissions] as? Int) ?? 0
            let data = FileManager.default.contents(atPath: full) ?? Data()
            files[path] = "\(mode & 0o111 != 0) \(data.base64EncodedString())"
        }
        return files
    }
}

private let planText = "---\nname: plan\ndescription: Before code\n---\n\nFill template.md.\n"

private func hookText(_ command: String) -> String {
    #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "\#(command)"}]}]}}"# + "\n"
}

private func gate(_ command: String = "echo gate", group: String? = nil) -> FlowLine {
    FlowLine(
        FlowPlace(agent: .claude, kind: .hook, name: "gate"),
        group: group,
        text: hookText(command)
    )
}

private func plan(group: String? = nil) -> FlowLine {
    FlowLine(
        FlowPlace(kind: .skill, name: "plan"),
        group: group,
        text: planText,
        files: [FlowLineFile(path: "template.md", data: Data("## Plan\n".utf8))]
    )
}

@Suite("Flow store folders")
struct FlowStoreLayoutTests {
    @Test("What agents share is read at the root, an agent's own in its folder; flow.json says the order and names")
    func readsPlaces() async throws {
        let fixture = try LayoutFixture()
        try fixture.write("Be short.", "default/rules/tone.md")
        try fixture.write(planText, "default/skills/plan/SKILL.md")
        try fixture.write("## Plan\n", "default/skills/plan/template.md")
        try fixture.write("Only here.", "default/claude/rules/tone.md")
        try fixture.write(planText, "default/claude/skills/plan/SKILL.md")
        try fixture.write("---\nname: scout\ndescription: Looks\n---\n", "default/claude/agents/scout.md")
        try fixture.write(hookText("echo gate"), "default/claude/hooks/gate/hook.json")
        var named = gate()
        named.title = "Gate"
        named.about = "Holds the reply"
        named.enabled = false
        let missing = FlowLine(FlowPlace(kind: .rule, name: "gone"), text: "")
        try fixture.writeManifest([named, missing, plan()])

        let snapshot = await fixture.store().load()
        let flow = try #require(snapshot.flow("default"))
        #expect(snapshot.issues.isEmpty)
        #expect(
            flow.lines.map(\.id) == [
                "claude/hooks/gate", "skills/plan", "claude/agents/scout.md", "claude/rules/tone.md",
                "claude/skills/plan", "rules/tone.md",
            ]
        )
        #expect(flow.line("claude/hooks/gate") == named)
        #expect(flow.line("skills/plan") == plan())
        #expect(flow.line("rules/tone.md")?.title == "tone")
    }

    @Test("A folder Drakkar does not know or without its main file is reported, never read, written or removed")
    func unknownFolders() async throws {
        let fixture = try LayoutFixture()
        try fixture.write("{}", "default/other/hooks/gate/hook.json")
        try fixture.write("x", "default/claude/commands/old.md")
        try fixture.write("draft", "default/skills/draft/notes.md")
        try fixture.write("todo", "default/todo.txt")
        try fixture.write("not a rule", "default/rules/notes.txt")
        let store = fixture.store()
        let unknown = "Drakkar does not know this folder, so nothing in it is read"
        let snapshot = await store.load()
        #expect(snapshot.flow("default")?.lines.isEmpty == true)
        #expect(
            snapshot.issues == [
                FlowIssue(file: "default/other", message: unknown, isSkippedFile: true),
                FlowIssue(
                    file: "default/skills/draft",
                    message: "the folder has no SKILL.md, so nothing in it is read",
                    isSkippedFile: true
                ),
                FlowIssue(file: "default/claude/commands", message: unknown, isSkippedFile: true),
            ]
        )

        let before = LayoutFixture.tree(fixture.url("default"))
        try await store.saveLine(gate(), in: "default", approvedByUser: true)
        try await store.deleteLine(gate().id, in: "default")
        var after = LayoutFixture.tree(fixture.url("default"))
        #expect(after.removeValue(forKey: "flow.json") != nil)
        #expect(after == before)
    }

    @Test("A symlinked skill folder or rule is written at its target; deleting it leaves the user's real folder")
    func symlinksStay() async throws {
        let fixture = try LayoutFixture()
        try fixture.temp.write(planText, to: "dotfiles/plan/SKILL.md")
        try fixture.temp.write("## Plan\n", to: "dotfiles/plan/template.md")
        try fixture.temp.write("Be short.", to: "dotfiles/tone.md")
        try fixture.link("default/skills/plan", to: "dotfiles/plan")
        try fixture.link("default/rules/tone.md", to: "dotfiles/tone.md")
        let store = fixture.store()
        let flow = try #require(await store.load().flow("default"))
        #expect(flow.lines.map(\.id) == ["rules/tone.md", "skills/plan"])
        #expect(flow.line("skills/plan")?.files.map(\.path) == ["template.md"])

        var tone = try #require(flow.line("rules/tone.md"))
        tone.text = "Be shorter."
        try await store.saveLine(tone, in: "default", approvedByUser: true)
        var edited = plan()
        edited.text = planText + "Then ask.\n"
        try await store.saveLine(edited, in: "default", approvedByUser: true)
        #expect(FlowLayout.isSymlink(fixture.url("default/rules/tone.md")))
        #expect(FlowLayout.isSymlink(fixture.url("default/skills/plan")))
        let dotfiles = fixture.temp.url.appending(path: "dotfiles", directoryHint: .isDirectory)
        #expect(try String(contentsOf: dotfiles.appending(path: "tone.md"), encoding: .utf8) == "Be shorter.")
        #expect(try String(contentsOf: dotfiles.appending(path: "plan/SKILL.md"), encoding: .utf8) == edited.text)

        let before = LayoutFixture.tree(dotfiles)
        try await store.deleteLine("skills/plan", in: "default")
        try await store.deleteLine("rules/tone.md", in: "default")
        #expect(LayoutFixture.tree(dotfiles) == before)
        #expect(!fixture.exists("default/skills/plan") && !fixture.exists("default/rules/tone.md"))
    }

    /// A flow whose `skills/` and `rules/` are symlinks to `dotfiles/`, with a skill and a rule of the group planning.
    private func linkedFlow() throws -> (LayoutFixture, dotfiles: URL) {
        let fixture = try LayoutFixture()
        try fixture.temp.write(planText, to: "dotfiles/skills/plan/SKILL.md")
        try fixture.temp.write("## Plan\n", to: "dotfiles/skills/plan/template.md")
        try fixture.temp.write("Be short.", to: "dotfiles/rules/tone.md")
        try fixture.link("default/skills", to: "dotfiles/skills")
        try fixture.link("default/rules", to: "dotfiles/rules")
        let tone = FlowLine(FlowPlace(kind: .rule, name: "tone"), group: "planning", text: "Be short.")
        try fixture.writeManifest(
            [plan(group: "planning"), tone],
            groups: [FlowGroup(id: "planning", name: "Planning")]
        )
        return (fixture, fixture.temp.url.appending(path: "dotfiles", directoryHint: .isDirectory))
    }

    @Test("Deleting a flow with symlinked folders keeps the links in history and their targets untouched")
    func deleteFlowLeavesLinkTargets() async throws {
        let (fixture, dotfiles) = try linkedFlow()
        let before = LayoutFixture.tree(dotfiles)
        let store = fixture.store()
        #expect(await store.load().flow("default")?.lines.map(\.id) == ["skills/plan", "rules/tone.md"])
        try await store.deleteFlow("default")
        #expect(LayoutFixture.tree(dotfiles) == before)
        #expect(await !store.history(of: "skills/plan", in: "default").isEmpty)
        let kept = try fixture.keptFlow("default")
        #expect(FlowLayout.isSymlink(kept.appending(path: "skills", directoryHint: .notDirectory)))
        #expect(FlowLayout.isSymlink(kept.appending(path: "rules", directoryHint: .notDirectory)))
    }

    @Test("A skill inside a symlinked folder is not deleted, alone or with its group; nothing changes")
    func linkedFolderRefuses() async throws {
        let (fixture, dotfiles) = try linkedFlow()
        let before = LayoutFixture.tree(dotfiles)
        let store = fixture.store()
        _ = await store.load()
        let manifest = fixture.text("default/flow.json")
        await #expect(throws: FlowStoreError.self) {
            try await store.deleteGroup("planning", in: "default", keepLines: false)
        }
        await #expect(throws: FlowStoreError.self) {
            try await store.deleteLine("skills/plan", in: "default")
        }
        #expect(LayoutFixture.tree(dotfiles) == before)
        #expect(fixture.text("default/flow.json") == manifest)
        #expect(await store.load().flow("default")?.lines.map(\.id) == ["skills/plan", "rules/tone.md"])

        // A file in it is removed as the file, its text kept in the history.
        try await store.deleteLine("rules/tone.md", in: "default")
        #expect(!FlowLayout.exists(dotfiles.appending(path: "rules/tone.md")))
        #expect(FlowLayout.isSymlink(fixture.url("default/rules")))
        #expect(await store.history(of: "rules/tone.md", in: "default").map(\.text) == ["Be short."])
    }

    @Test("Deleting a flow keeps everything in its folder, folders and files that are no lines too")
    func deleteFlowKeepsAll() async throws {
        let fixture = try LayoutFixture()
        let store = fixture.store()
        try await store.saveLine(plan(), in: "default", approvedByUser: true)
        let others = ["notes/README.md": "notes", "claude/commands/x.txt": "draft", "todo.txt": "todo"]
        for (path, text) in others { try fixture.write(text, "default/\(path)") }
        try await store.deleteFlow("default")
        #expect(!fixture.exists("default"))
        let kept = try fixture.keptFlow("default")
        for (path, text) in others.merging(["skills/plan/template.md": "## Plan\n"], uniquingKeysWith: { $1 }) {
            #expect(try String(contentsOf: kept.appending(path: path), encoding: .utf8) == text)
        }
        #expect(await !store.history(of: "skills/plan", in: "default").isEmpty)
    }

    @Test("Drakkar's own write is no edit outside: a waiting skill stays unmarked, an allowed hook allowed")
    func ownWriteIsNoOutsideEdit() async throws {
        let fixture = try LayoutFixture()
        let store = fixture.store()
        let stream = await store.snapshots()
        var running = plan()
        running.text = planText + "Log: !`git log`\n"
        try await store.saveLine(running, in: "default", approvedByUser: false)
        try await store.saveLine(gate(), in: "default", approvedByUser: true)
        for path in ["flow.json", "skills/plan/SKILL.md", "skills/plan/template.md", "claude/hooks/gate/hook.json"] {
            fixture.touch("default/\(path)")
        }
        try fixture.write("Marker", "default/rules/marker.md")
        fixture.touch("default/rules/marker.md")
        #expect(await eventually { await store.load().flow("default")?.line("rules/marker.md") != nil })

        let snapshot = await store.load()
        #expect(snapshot.awaitingApproval == [FlowLineRef(flow: "default", line: "skills/plan")])
        #expect(snapshot.changedBy.isEmpty)
        withExtendedLifetime(stream) {}
    }

    @Test("A line and one of the same name in another place keep their own files, Allow and history")
    func sameNames() async throws {
        let fixture = try LayoutFixture()
        let store = fixture.store()
        let shared = FlowLine(FlowPlace(kind: .rule, name: "tone"), text: "For all.")
        let own = FlowLine(FlowPlace(agent: .claude, kind: .rule, name: "tone"), text: "For one.")
        for line in [shared, own] { try await store.saveLine(line, in: "default", approvedByUser: true) }
        var edited = own
        edited.text = "For one agent."
        try await store.saveLine(edited, in: "default", approvedByUser: true)
        #expect(await store.load().flow("default")?.lines == [shared, edited])
        #expect(await store.history(of: own.id, in: "default").map(\.text) == ["For one."])
        #expect(await store.history(of: shared.id, in: "default").isEmpty)
    }
}
