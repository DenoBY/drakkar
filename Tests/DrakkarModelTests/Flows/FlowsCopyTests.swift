import Foundation
import Testing

@testable import DrakkarModel

/// The copy of the Mac's flows a host keeps: which flow a project follows, what of it runs, and its version.
@Suite("Flows copy")
struct FlowsCopyTests {
    static let check = FlowLine(
        id: "no-commit",
        title: "No commit",
        kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Bash: git commit*", action: .command("swift test")))
    )
    static let rule = FlowLine(id: "tests-first", title: "Tests first", kind: .rule(text: "Write the test first."))
    static let planned = FlowLine(id: "plan", title: "Plan", set: "planning", kind: .rule(text: "Plan first."))
    static let skill = FlowLine(
        id: "release",
        title: "Release",
        kind: .skill(
            FlowSkill(
                name: "release",
                when: "When releasing",
                body: "Run the script.",
                files: [FlowSkillFile(path: "run.sh", data: Data([0, 1, 0xFF]), digest: "d", executable: true)]
            )
        )
    )
    static let work = Flow(
        slug: "work",
        name: "Work",
        lines: [check, rule, planned, skill],
        sets: [FlowSet(id: "planning", name: "Planning", enabled: false)],
        folders: ["plan": "planning"]
    )
    static let first = Flow(slug: Flow.firstSlug, name: Flow.firstName, lines: [rule])

    @Test("A project follows the flow it names, else the default, else Default, else the first")
    func flowOfAProject() {
        let copy = FlowsCopy(flows: [Self.first, Self.work], awaiting: [], defaultFlow: "work")
        #expect(copy.flow(assigned: "default")?.slug == "default")
        #expect(copy.flow(assigned: nil)?.slug == "work")
        #expect(copy.flow(assigned: "gone")?.slug == "work")
        let noDefault = FlowsCopy(flows: [Self.work, Self.first], awaiting: [], defaultFlow: "gone")
        #expect(noDefault.flow(assigned: nil)?.slug == "default")
        #expect(FlowsCopy(flows: [Self.work], awaiting: [], defaultFlow: nil).flow(assigned: nil)?.slug == "work")
        #expect(FlowsCopy.empty.flow(assigned: nil) == nil)
    }

    @Test("A line waiting for Allow, or in a set that is off, does not run, and its rule is left out")
    func runnable() {
        let copy = FlowsCopy(
            flows: [Self.work],
            awaiting: [FlowLineRef(flow: "work", line: "no-commit")],
            defaultFlow: nil
        )
        #expect(copy.runnableLine("no-commit", inFlow: "work") == nil)
        #expect(copy.runnableLine("plan", inFlow: "work") == nil)
        #expect(copy.runnableLine("tests-first", inFlow: "work") == Self.rule)
        #expect(copy.runnableLine("tests-first", inFlow: "gone") == nil)
        let rules = copy.rulesContext(assigned: "work", limit: 10_000)?.text ?? ""
        #expect(rules.contains("Write the test first."))
        #expect(!rules.contains("Plan first."))
        // The copy itself keeps every line as the Mac has it.
        #expect(copy.flow("work")?.line("no-commit")?.enabled == true)
    }

    @Test("The version is the same for the same flows, whatever order the waiting lines come in, and new for others")
    func version() throws {
        let waiting: Set = [FlowLineRef(flow: "work", line: "no-commit"), FlowLineRef(flow: "work", line: "plan")]
        let one = FlowsCopy(flows: [Self.first, Self.work], awaiting: waiting, defaultFlow: "work")
        let two = FlowsCopy(flows: [Self.first, Self.work], awaiting: waiting, defaultFlow: "work")
        #expect(one.version == two.version)
        #expect(one.version.count == 64)
        #expect(FlowsCopy(flows: [Self.first, Self.work], awaiting: [], defaultFlow: "work").version != one.version)
        #expect(FlowsCopy(flows: [Self.first, Self.work], awaiting: waiting, defaultFlow: nil).version != one.version)
    }

    @Test("A copy goes through JSON whole: every kind of line, sets, folders and a skill's bytes")
    func roundTrip() throws {
        let kinds = [
            FlowLine(id: "fits", title: "Fits", kind: .ruleWhenFits(when: "When x", text: "Do y.")),
            FlowLine(
                id: "reviewer",
                title: "Reviewer",
                kind: .role(FlowRole(callItFor: "Reviewing", instructions: "R."))
            ),
            FlowLine(id: "built", title: "Built", kind: .roleDone(FlowRoleDone(role: "reviewer", command: "make"))),
            FlowLine(id: "branch", title: "Branch", kind: .messageCommand(FlowCommand(command: "git branch"))),
            FlowLine(
                id: "done",
                title: "Done",
                kind: .finishCheck(
                    FlowFinishCheck(condition: .filesChanged, action: .handTo(role: "reviewer", message: ""))
                )
            ),
            FlowLine(
                id: "hook",
                title: "Hook",
                kind: .rawHook(FlowRawHook(event: "Stop", handler: #"{"type":"command"}"#))
            ),
            FlowLine(id: "plugin", title: "Plugin", enabled: false, kind: .plugin(name: "tools")),
        ]
        var work = Self.work
        work.lines += kinds
        let copy = FlowsCopy(flows: [work], awaiting: [FlowLineRef(flow: "work", line: "plugin")], defaultFlow: "work")
        let decoded = try JSONDecoder().decode(FlowsCopy.self, from: JSONEncoder().encode(copy))
        #expect(decoded == copy)
        #expect(decoded.version == copy.version)
        // As an event's payload, whose numbers are doubles: a time limit stays what it was.
        var limited = copy
        limited.flows[0].lines.append(
            FlowLine(
                id: "slow",
                title: "Slow",
                kind: .messageCommand(FlowCommand(command: "x", timeLimit: .seconds(3599)))
            )
        )
        #expect(try JSONValue(encoding: limited).decode(FlowsCopy.self) == limited)
    }
}
