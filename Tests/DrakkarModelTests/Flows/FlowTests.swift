import DrakkarModel
import Foundation
import Testing

private func rule(_ id: String, enabled: Bool = true, set: String? = nil) -> FlowLine {
    FlowLine(id: id, title: id, enabled: enabled, set: set, kind: .rule(text: "Text."))
}

private func role(_ id: String, enabled: Bool = true, set: String? = nil) -> FlowLine {
    FlowLine(id: id, title: id, enabled: enabled, set: set, kind: .role(FlowRole(callItFor: "x", instructions: "y")))
}

private func roleDone(_ id: String, role: String, enabled: Bool = true) -> FlowLine {
    FlowLine(id: id, title: id, enabled: enabled, kind: .roleDone(FlowRoleDone(role: role, command: "make lint")))
}

private func flow(_ lines: [FlowLine], sets: [FlowSet] = []) -> Flow {
    Flow(slug: "default", name: "Default", lines: lines, sets: sets)
}

@Suite("Flow sets")
struct FlowTests {
    private static let on = FlowSet(id: "on", name: "On")
    private static let off = FlowSet(id: "off", name: "Off", enabled: false)

    @Test("A line works when it is on and so is its set; a set the flow lacks keeps it off")
    func isActive() {
        let lines = [
            rule("plain"), rule("switched-off", enabled: false), rule("in-on", set: "on"),
            rule("in-off", set: "off"), rule("off-in-on", enabled: false, set: "on"), rule("unknown", set: "gone"),
        ]
        let flow = flow(lines, sets: [Self.on, Self.off])
        #expect(lines.filter(flow.isActive).map(\.id) == ["plain", "in-on"])
    }

    @Test("A role-done line works only while its role works and is in its role's set")
    func roleDoneFollowsRole() {
        let lines = [
            role("in-on", set: "on"), role("in-off", set: "off"), role("free"), role("switched-off", enabled: false),
            rule("not-a-role"),
            roleDone("after-on", role: "in-on"), roleDone("after-off", role: "in-off"),
            roleDone("after-free", role: "free"), roleDone("after-switched-off", role: "switched-off"),
            roleDone("after-missing", role: "missing"), roleDone("after-rule", role: "not-a-role"),
            roleDone("own-switch-off", role: "in-on", enabled: false),
        ]
        let flow = flow(lines, sets: [Self.on, Self.off])
        #expect(
            lines.filter(flow.isActive).map(\.id) == ["in-on", "free", "not-a-role", "after-on", "after-free"]
        )
        let sets = ["after-on", "after-off", "after-free", "after-missing", "in-off"].map { id in
            flow.line(id).flatMap(flow.setOf)
        }
        #expect(sets == ["on", "off", nil, nil, "off"])
    }

    @Test("A runnable flow turns off every line that does not work and keeps the rest")
    func runnable() {
        let flow = flow(
            [rule("a"), rule("b", set: "off"), role("r", set: "off"), roleDone("d", role: "r")],
            sets: [Self.off]
        )
        let runnable = flow.runnable
        #expect(runnable.lines.map(\.enabled) == [true, false, false, false])
        #expect(runnable.lines.map(\.id) == flow.lines.map(\.id))
        #expect(runnable.sets == flow.sets)
    }

    @Test("Lines that start working are found, however they started")
    func newlyActive() {
        let before = flow(
            [
                rule("switch", enabled: false), rule("in-off", set: "off"), rule("leaves-off", set: "off"),
                rule("unknown", set: "later"), role("reviewer", set: "off"), roleDone("after", role: "reviewer"),
                rule("stays"), rule("goes-off"),
            ],
            sets: [Self.off]
        )
        var after = before
        after.sets = [FlowSet(id: "off", name: "Off"), FlowSet(id: "later", name: "Later")]
        after.lines[0].enabled = true
        after.lines[7].enabled = false
        after.lines.append(rule("added"))
        #expect(
            after.newlyActive(from: before).map(\.id) == [
                "switch", "in-off", "leaves-off", "unknown", "reviewer", "after", "added",
            ]
        )

        var moved = before
        moved.lines[2].set = nil
        moved.lines[4].set = nil
        #expect(moved.newlyActive(from: before).map(\.id) == ["leaves-off", "reviewer", "after"])

        var setRemoved = flow([rule("a", set: "on"), rule("b", set: "gone")], sets: [Self.on])
        let removedBefore = setRemoved
        setRemoved.sets = []
        #expect(setRemoved.newlyActive(from: removedBefore).isEmpty)
        #expect(before.newlyActive(from: before).isEmpty)
    }

    @Test("Lines turned on, added or moved inside sets that are off are armed; working lines are not")
    func newlyArmed() {
        let slow = FlowSet(id: "slow", name: "Slow", enabled: false)
        let before = flow(
            [
                rule("turned-on", enabled: false, set: "off"), rule("moved", set: "off"),
                role("reviewer", enabled: false, set: "off"), roleDone("after", role: "reviewer"),
                rule("untouched", set: "off"), rule("works", set: "on"), rule("still-off", enabled: false, set: "off"),
            ],
            sets: [Self.on, Self.off, slow]
        )
        var after = before
        after.lines[0].enabled = true
        after.lines[1].set = "slow"
        after.lines[2].enabled = true
        after.lines[5].set = nil
        after.lines.append(rule("added", set: "off"))
        #expect(after.isArmed(after.lines[3]) && !before.isArmed(before.lines[3]))
        #expect(after.newlyArmed(from: before).map(\.id) == ["turned-on", "moved", "reviewer", "after", "added"])
        #expect(after.newlyActive(from: before).isEmpty)

        var both = after
        both.sets[1].enabled = true
        #expect(
            both.needsAllowAgain(from: before).map(\.id) == [
                "turned-on", "moved", "reviewer", "after", "untouched", "added",
            ]
        )
        #expect(before.needsAllowAgain(from: before).isEmpty)
    }
}

@Suite("Flow paths")
struct FlowPathTests {
    @Test("A line's path is in the set folder it was read from; a skill folder's file is its SKILL.md")
    func paths() {
        let skill = FlowLine(
            id: "plan",
            title: "Plan",
            set: "planning",
            kind: .skill(FlowSkill(name: "plan", when: "Planning", body: "Plan."))
        )
        var file = skill
        file.kind = .skill(FlowSkill(name: "plan", when: "Planning", body: "Plan.", isFolder: false))
        let keep = rule("keep")
        let flow = Flow(slug: "default", name: "Default", lines: [skill, keep], folders: ["plan": "planning"])
        #expect(flow.itemPath(of: skill) == "planning/plan")
        #expect(flow.filePath(of: skill) == "planning/plan/SKILL.md")
        #expect(flow.filePath(of: file) == "planning/plan.md")
        #expect(flow.itemPath(of: keep) == "keep.md" && flow.filePath(of: keep) == "keep.md")
    }

    @Test("Block once is a command's: a reminder keeps it hidden until the check runs a command again")
    func blockOnceAcrossActions() {
        var line = FlowLine(
            id: "gate",
            title: "Gate",
            kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Edit", action: .command("exit 1")))
        )
        #expect(line.commandBlocking == .always)
        line.setBlocking(.once)
        #expect(line.commandBlocking == .once)
        guard case .toolCheck(var check) = line.kind else { return }
        check.action = .reminder("exit 1")
        line.kind = .toolCheck(check)
        #expect(line.commandBlocking == nil)
        check.action = .command("exit 1")
        line.kind = .toolCheck(check)
        #expect(line.commandBlocking == .once)

        var finish = FlowLine(
            id: "review",
            title: "Review",
            kind: .finishCheck(FlowFinishCheck(action: .handTo(role: "reviewer", message: "")))
        )
        #expect(finish.commandBlocking == nil)
        finish.setBlocking(.once)
        #expect(finish.commandBlocking == nil)
        #expect(FlowLine(id: "x", title: "X", kind: .rule(text: "")).commandBlocking == nil)
    }

    @Test("A setting no agent has keeps the line off, whatever its switch and set say, until it is changed")
    func retiredSettings() {
        func check(_ check: FlowFinishCheck) -> FlowLine {
            FlowLine(id: "gate", title: "Gate", kind: .finishCheck(check))
        }
        let retired: [(FlowRetiredSetting, FlowFinishCheck)] = [
            (.filesChanged, FlowFinishCheck(condition: .filesChanged, action: .command("make"))),
            (.handTo, FlowFinishCheck(action: .handTo(role: "reviewer", message: ""))),
            (.blockOnce, FlowFinishCheck(action: .command("make"), blocking: .once)),
        ]
        let working = Flow(slug: "a", name: "A", lines: [check(FlowFinishCheck(action: .command("make")))])
        for (setting, kind) in retired {
            let flow = Flow(slug: "a", name: "A", lines: [check(kind)])
            #expect(flow.lines[0].retiredSetting == setting)
            #expect(!flow.isActive(flow.lines[0]) && !flow.isArmed(flow.lines[0]))
            #expect(flow.runnable.lines[0].enabled == false)
            // Changed by someone else than the user, it starts to work: that waits for Allow.
            #expect(working.needsAllowAgain(from: flow).map(\.id) == ["gate"])
        }
        #expect(working.isActive(working.lines[0]))
        #expect(check(FlowFinishCheck(action: .reminder("x"), blocking: .once)).retiredSetting == nil)
    }
}
