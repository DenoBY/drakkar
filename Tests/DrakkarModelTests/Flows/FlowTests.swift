import DrakkarModel
import Foundation
import Testing

private func rule(_ name: String, enabled: Bool = true, group: String? = nil) -> FlowLine {
    FlowLine(FlowPlace(kind: .rule, name: name), enabled: enabled, group: group, text: "Text.")
}

private func flow(_ lines: [FlowLine], groups: [FlowGroup] = []) -> Flow {
    Flow(slug: "default", name: "Default", lines: lines, groups: groups)
}

private func names(_ lines: [FlowLine]) -> [String] { lines.map(\.place.name) }

@Suite("Flow groups")
struct FlowTests {
    private static let on = FlowGroup(id: "on", name: "On")
    private static let off = FlowGroup(id: "off", name: "Off", enabled: false)

    @Test("A line works when it is on and so is its group; a group the flow lacks keeps it off")
    func isActive() {
        let lines = [
            rule("plain"), rule("switched-off", enabled: false), rule("in-on", group: "on"),
            rule("in-off", group: "off"), rule("off-in-on", enabled: false, group: "on"),
            rule("unknown", group: "gone"),
        ]
        let flow = flow(lines, groups: [Self.on, Self.off])
        #expect(names(lines.filter(flow.isActive)) == ["plain", "in-on"])
        #expect(flow.runnable.lines.map(\.enabled) == [true, false, true, false, false, false])
        #expect(flow.runnable.groups == flow.groups)
    }

    @Test("Lines that start working are found, however they started")
    func newlyActive() {
        let before = flow(
            [
                rule("switch", enabled: false), rule("in-off", group: "off"), rule("leaves-off", group: "off"),
                rule("unknown", group: "later"), rule("stays"), rule("goes-off"),
            ],
            groups: [Self.off]
        )
        var after = before
        after.groups = [FlowGroup(id: "off", name: "Off"), FlowGroup(id: "later", name: "Later")]
        after.lines[0].enabled = true
        after.lines[5].enabled = false
        after.lines.append(rule("added"))
        #expect(names(after.newlyActive(from: before)) == ["switch", "in-off", "leaves-off", "unknown", "added"])

        var moved = before
        moved.lines[2].group = nil
        #expect(names(moved.newlyActive(from: before)) == ["leaves-off"])
        #expect(before.newlyActive(from: before).isEmpty)
    }

    @Test("Lines turned on, added or moved inside groups that are off are armed; working lines are not")
    func newlyArmed() {
        let slow = FlowGroup(id: "slow", name: "Slow", enabled: false)
        let before = flow(
            [
                rule("turned-on", enabled: false, group: "off"), rule("moved", group: "off"),
                rule("untouched", group: "off"), rule("works", group: "on"),
                rule("still-off", enabled: false, group: "off"),
            ],
            groups: [Self.on, Self.off, slow]
        )
        var after = before
        after.lines[0].enabled = true
        after.lines[1].group = "slow"
        after.lines[3].group = nil
        after.lines.append(rule("added", group: "off"))
        #expect(names(after.newlyArmed(from: before)) == ["turned-on", "moved", "added"])
        #expect(after.newlyActive(from: before).isEmpty)

        after.groups[1].enabled = true
        #expect(names(after.needsAllowAgain(from: before)) == ["turned-on", "moved", "untouched", "added"])
        #expect(before.needsAllowAgain(from: before).isEmpty)
    }

    @Test("An agent loads what is shared and its own; of two of one kind and name its own")
    func working() {
        let shared = FlowLine(FlowPlace(kind: .skill, name: "plan"), text: "Every agent's.")
        let own = FlowLine(FlowPlace(agent: .claude, kind: .skill, name: "plan"), text: "Its own.")
        let flow = flow([shared, own, rule("a"), rule("off", enabled: false)])
        #expect(flow.working(for: .claude).map(\.id) == ["claude/skills/plan", "rules/a.md"])
        #expect(flow.working(for: .shell).map(\.id) == ["skills/plan", "rules/a.md"])
    }
}

@Suite("Flow places")
struct FlowPlaceTests {
    // swiftlint:disable large_tuple - a path, its line and its file read as rows
    @Test(
        "A path names a line, and the file of its folder",
        arguments: [
            ("rules/tone.md", "rules/tone.md", nil), ("skills/plan", "skills/plan", nil),
            ("skills/plan/SKILL.md", "skills/plan", nil), ("skills/plan/a/b.md", "skills/plan", "a/b.md"),
            ("claude/hooks/gate/hook.json", "claude/hooks/gate", nil),
            ("claude/hooks/gate/check.py", "claude/hooks/gate", "check.py"),
            ("claude/agents/reviewer.md", "claude/agents/reviewer.md", nil),
            ("claude/rules/x.md", "claude/rules/x.md", nil),
        ] as [(String, String, String?)]
    )
    // swiftlint:enable large_tuple
    func paths(path: String, id: String, file: String?) throws {
        let found = try #require(FlowPlace.parse(path, agents: [.claude]))
        #expect(found.place.path == id && found.file == file)
        #expect(FlowPlace.parse(id, agents: [.claude])?.place == found.place)
        #expect(FlowPlace.parse(found.place.mainPath, agents: [.claude])?.place == found.place)
    }

    @Test("The file of a subagent has the ending its agent reads")
    func subagentFiles() {
        let place = FlowPlace(agent: .codex, kind: .subagent, name: "reviewer")
        #expect(place.path == "codex/agents/reviewer.toml" && place.mainFileName == "reviewer.toml")
        #expect(FlowPlace.parse(place.path, agents: [.codex])?.place == place)
        #expect(FlowPlace.parse("codex/agents/reviewer.md", agents: [.codex]) == nil)
        #expect(FlowPlace.parse("claude/agents/reviewer.toml", agents: [.claude]) == nil)
    }

    @Test(
        "A path that climbs out, is hidden, or is no line's place names nothing",
        arguments: [
            "../rules/a.md", "/rules/a.md", "rules/../a.md", "rules/sub/a.md", "rules/a.txt", "flow.json", "rules",
            "skills/plan/../../x", "skills/plan/.env", "skills/plan//x", "skills/plan/skill.MD", "hooks/gate/hook.json",
            "agents/a.md", "codex/hooks/gate/hook.json", "claude/commands/a.md", "claude", "",
        ]
    )
    func refused(path: String) {
        #expect(FlowPlace.parse(path, agents: [.claude]) == nil)
    }
}
