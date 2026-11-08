import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Flows page plugins")
struct FlowsPagePluginTests {
    private static func plugin(_ slug: String, name: String? = nil, waiting: Bool = false) -> ImportedFlowPlugin {
        ImportedFlowPlugin(
            slug: slug,
            source: .folder("/p/\(slug)"),
            contents: FlowPluginContents(name: name ?? slug, skills: 2),
            allowKey: waiting ? "key" : nil,
            isAllowed: !waiting,
            // A plugin waiting after an Update keeps the copy allowed before.
            loadedFolder: URL(filePath: "/imported/\(slug)@\(waiting ? "old" : "new")")
        )
    }

    private static func line(_ id: String, _ plugin: String, enabled: Bool = true) -> FlowLine {
        FlowLine(id: id, title: plugin, enabled: enabled, kind: .plugin(name: plugin))
    }

    @Test("The first plugin of a name loads; a later one with that name or named drakkar clashes")
    func statuses() {
        let imported = [
            Self.plugin("one"), Self.plugin("one-copy", name: "One"), Self.plugin("mine", name: "drakkar"),
            Self.plugin("wait", waiting: true),
        ]
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                Self.line("a", "one"), Self.line("b", "one-copy"), Self.line("c", "mine"), Self.line("d", "wait"),
                Self.line("e", "gone"), Self.line("off", "one", enabled: false),
            ]
        )
        let statuses = FlowsPage.pluginStatuses(of: flow, imported: imported, ownPlugin: "drakkar")
        #expect(statuses["a"] == .loads(imported[0]))
        #expect(statuses["b"] == .clash(name: "One"))
        #expect(statuses["c"] == .clash(name: "drakkar"))
        #expect(statuses["d"] == .waitingForAllow(imported[3]))
        #expect(statuses["e"] == .missing)
        #expect(statuses["d"].map { FlowsPage.pluginDetail($0, dialect: flowDialect) } == "updated · waiting for Allow")
        #expect(
            FlowsPage.pluginLinks(of: flow, imported: imported, ownPlugin: "drakkar") == [
                FlowPluginLink(name: "one", folder: URL(filePath: "/imported/one@new")),
                FlowPluginLink(name: "wait", folder: URL(filePath: "/imported/wait@old")),
            ]
        )
    }

    @Test("A plugin whose copy can't be read says why, keeps its source tag and loads nothing")
    func notLoaded() {
        let broken = UnreadableFlowPlugin(
            slug: "team",
            source: .git("https://example.com/team.git"),
            problem: .manifest(.badManifest("plugin.json: unexpected end of file around line 1, column 9"))
        )
        let gone = UnreadableFlowPlugin(
            slug: "tokens",
            source: .folder("/p/tokens"),
            problem: .copyMissing("~/imported/tokens@abc")
        )
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                Self.line("a", "team"), Self.line("b", "tokens"), Self.line("c", "old"), Self.line("d", "tokens-2"),
            ]
        )
        let imported = [Self.plugin("tokens-2", name: "tokens")]
        let statuses = FlowsPage.pluginStatuses(
            of: flow,
            imported: imported,
            unreadable: [broken, gone],
            ownPlugin: "drakkar"
        )
        #expect(statuses["a"] == .notLoaded(broken))
        #expect(statuses["b"] == .notLoaded(gone))
        #expect(statuses["c"] == .missing)
        // Nothing of an unreadable plugin loads, so its name is free for the next line.
        #expect(statuses["d"] == .loads(imported[0]))
        #expect(
            statuses["a"].map { FlowsPage.pluginSummary($0, dialect: flowDialect) }
                == "not loaded: plugin.json can’t be read"
        )
        #expect(
            statuses["b"].map { FlowsPage.pluginSummary($0, dialect: flowDialect) } == "not loaded: its copy is missing"
        )
        #expect(
            statuses["a"].flatMap { FlowsPage.pluginProblem($0, dialect: flowDialect) }
                == "Not a Claude plugin: plugin.json: unexpected end of file around line 1, column 9."
        )
        #expect(
            statuses["b"].flatMap { FlowsPage.pluginProblem($0, dialect: flowDialect) }
                == "Its copy ~/imported/tokens@abc is missing."
        )
        let noManifest = UnreadableFlowPlugin(slug: "x", source: .folder("/p/x"), problem: .manifest(.noManifest))
        #expect(
            FlowsPage.pluginProblem(.notLoaded(noManifest), dialect: flowDialect)
                == "Its copy has no .claude-plugin/plugin.json."
        )
        #expect(statuses["c"].flatMap { FlowsPage.pluginProblem($0, dialect: flowDialect) } == nil)
        #expect(FlowsPage.pluginTag(statuses["a"]) == "plugin · git")
        #expect(FlowsPage.pluginTag(statuses["b"]) == "plugin · folder")
        #expect(FlowsPage.pluginTag(statuses["c"]) == "plugin")
        #expect(
            FlowsPage.pluginLinks(of: flow, imported: imported, ownPlugin: "drakkar") == [
                FlowPluginLink(name: "tokens-2", folder: URL(filePath: "/imported/tokens-2@new"))
            ]
        )
    }

    @Test("A new plugin gets a line unless the flow has it; another plugin of its name is refused")
    func pluginLine() throws {
        let stage = FlowPluginStage(
            id: ".stage-1",
            slug: "one",
            source: .folder("/p"),
            contents: FlowPluginContents(name: "One"),
            allowKey: nil
        )
        let empty = Flow(slug: "f", name: "F", lines: [FlowLine(id: "one", title: "x", kind: .rule(text: "x"))])
        let line = try #require(
            try FlowsPage.pluginLine(for: stage, in: empty, imported: [], reserved: flowDialect.reservedNames)
        )
        #expect(line.id == "one-2")
        #expect(line.kind == .plugin(name: "one"))
        let has = Flow(slug: "f", name: "F", lines: [Self.line("p", "one")])
        #expect(try FlowsPage.pluginLine(for: stage, in: has, imported: [], reserved: flowDialect.reservedNames) == nil)
        let clash = Flow(slug: "f", name: "F", lines: [Self.line("p", "other")])
        #expect(throws: FlowPluginError.nameClash("One")) {
            try FlowsPage.pluginLine(
                for: stage,
                in: clash,
                imported: [Self.plugin("other", name: "one")],
                reserved: flowDialect.reservedNames
            )
        }
    }

    @Test("Agents and skills from ~/.claude get file names the flow does not have")
    func homeLines() {
        let items = [
            ClaudeHomeItems.agent(file: "reviewer.md", text: "Review."),
            ClaudeHomeItems.command(file: "reviewer.md", text: "Run."),
        ]
        let flow = Flow(slug: "f", name: "F", lines: [FlowLine(id: "reviewer", title: "R", kind: .rule(text: "x"))])
        let lines = FlowsPage.lines(from: items, in: flow, reserved: flowDialect.reservedNames)
        #expect(lines.map(\.id) == ["reviewer-2", "reviewer-3"])
        guard case .skill(let skill) = lines[1].kind else {
            Issue.record("Not a skill")
            return
        }
        #expect(skill.name == "reviewer-3")
    }

    @Test("A plugin block counts what it holds as a set does, tags its source, lists its parts by group")
    func pluginBlock() {
        let contents = FlowPluginContents(
            name: "team",
            skills: [FlowPluginItem(name: "commits", description: "Writing commits"), FlowPluginItem(name: "docs")],
            agents: [FlowPluginItem(name: "linter", description: "Linting")],
            hooks: [FlowPluginHook(event: "PostToolUse", matcher: "Edit|Write", handler: "./lint.sh")]
        )
        let git = ImportedFlowPlugin(
            slug: "team",
            source: .git("https://example.com/team.git"),
            contents: contents,
            allowKey: nil,
            isAllowed: true,
            loadedFolder: URL(filePath: "/tmp/team")
        )
        #expect(FlowsPage.pluginSummary(.loads(git), dialect: flowDialect) == "2 skills · 1 role · 1 hook")
        #expect(FlowsPage.pluginSummary(.waitingForAllow(git), dialect: flowDialect) == "2 skills · 1 role · 1 hook")
        #expect(FlowsPage.pluginSummary(.missing, dialect: flowDialect) == "not imported on this Mac")
        #expect(FlowsPage.pluginTag(.loads(git)) == "plugin · git")
        #expect(FlowsPage.pluginTag(.missing) == "plugin")
        let entries = FlowsPage.pluginEntries(contents, dialect: flowDialect)
        #expect(entries.map(\.kind) == [.skill, .skill, .role, .hook])
        #expect(entries.map(\.name) == ["commits", "docs", "linter", "PostToolUse · Edit|Write"])
        #expect(entries.map(\.detail) == ["Writing commits", "", "Linting", "after Edit, Write: ./lint.sh"])
    }

    @Test("The Allow box of an update shows in Added only what the copy before did not run; else all it runs")
    func pluginRuns() {
        let lint = FlowPluginHook(event: "PostToolUse", matcher: "Edit|Write", handler: "./lint.sh")
        let start = FlowPluginHook(event: "SessionStart", matcher: "", handler: "./hello.sh")
        let before = FlowPluginContents(name: "team", hooks: [start])
        let after = FlowPluginContents(name: "team", hooks: [start, lint], programs: ["bin/tool"])
        #expect(
            FlowsPage.pluginRuns(after, before: before, isUpdate: true)
                == [AllowRow("PostToolUse · Edit|Write → ./lint.sh", in: .added), AllowRow("bin/tool", in: .added)]
        )
        let all = ["SessionStart → ./hello.sh", "PostToolUse · Edit|Write → ./lint.sh", "bin/tool"]
        // Loaded for the first time: all it runs is new.
        #expect(FlowsPage.pluginRuns(after, before: nil, isUpdate: false) == all.map { AllowRow($0, in: .added) })
        // An update whose copy before is not read yet can't name the difference.
        #expect(FlowsPage.pluginRuns(after, before: nil, isUpdate: true) == all.map { AllowRow($0) })
        // A script changed in place adds no line: all of it shows, without groups.
        #expect(
            FlowsPage.pluginRuns(before, before: before, isUpdate: true) == [AllowRow("SessionStart → ./hello.sh")]
        )
    }
}
