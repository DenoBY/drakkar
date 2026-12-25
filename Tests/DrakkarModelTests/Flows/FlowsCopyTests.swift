import Foundation
import Testing

@testable import DrakkarModel

/// The copy of the Mac's flows a host keeps: which flow a project follows, what of it runs, and its version.
@Suite("Flows copy")
struct FlowsCopyTests {
    static let check = FlowLine(
        FlowPlace(agent: .claude, kind: .hook, name: "no-commit"),
        text: #"{"hooks": {"PreToolUse": []}}"#
    )
    static let rule = FlowLine(FlowPlace(kind: .rule, name: "tests-first"), text: "Write the test first.")
    static let planned = FlowLine(FlowPlace(kind: .rule, name: "plan"), group: "planning", text: "Plan first.")
    static let script = FlowLine(
        FlowPlace(kind: .skill, name: "release"),
        text: "Run the script.",
        files: [FlowLineFile(path: "run.sh", data: Data([0, 1, 0xFF]), digest: "d", executable: true)]
    )
    static let work = Flow(
        slug: "work",
        name: "Work",
        lines: [check, rule, planned, script],
        groups: [FlowGroup(id: "planning", name: "Planning", enabled: false)]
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

    @Test("A line waiting for Allow, or in a group that is off, does not run, and its rule is left out")
    func runnable() {
        let copy = FlowsCopy(
            flows: [Self.work],
            awaiting: [FlowLineRef(flow: "work", line: Self.check.id)],
            defaultFlow: nil
        )
        let running = copy.running(assigned: "work")
        #expect(running?.line(Self.check.id)?.enabled == false)
        #expect(running?.line(Self.planned.id)?.enabled == false)
        #expect(running?.line(Self.rule.id) == Self.rule)
        let rules = copy.rulesContext(assigned: "work", agent: .claude, limit: 10_000)?.text ?? ""
        #expect(rules.contains("Write the test first."))
        #expect(!rules.contains("Plan first."))
        // The copy itself keeps every line as the Mac has it.
        #expect(copy.flow("work")?.line(Self.check.id)?.enabled == true)
    }

    static func skill(_ name: String, body: String, agent: AgentKind? = nil) -> FlowLine {
        FlowLine(FlowPlace(agent: agent, kind: .skill, name: name), text: body)
    }

    static func hook(_ name: String, _ text: String) -> FlowLine {
        FlowLine(FlowPlace(agent: .claude, kind: .hook, name: name), text: text)
    }

    @Test("A project runs the default flow with its own flow added; on the default alone it runs only that")
    func runningAddsTheOwnFlow() {
        let base = Flow(slug: "default", name: "Default", lines: [Self.rule, Self.skill("lint", body: "Lint.")])
        let own = Flow(
            slug: "backend",
            name: "Backend",
            lines: [FlowLine(FlowPlace(kind: .rule, name: "small-commits"), text: "Commit small."), Self.planned],
            groups: [FlowGroup(id: "planning", name: "Planning", enabled: true)]
        )
        let copy = FlowsCopy(flows: [base, own], awaiting: [], defaultFlow: nil)

        let running = copy.running(assigned: "backend")
        #expect(running?.slug == "backend")
        #expect(running?.name == "Default + Backend")
        #expect(
            running?.lines.map(\.id) == [
                "rules/tests-first.md", "skills/lint", "rules/small-commits.md", "rules/plan.md",
            ]
        )
        // Out of its group, a line works as its own flow made it.
        #expect(running?.line(Self.planned.id)?.enabled == true)
        #expect(running?.line(Self.planned.id)?.group == nil)
        #expect(running.map { $0.runnable } == running)
        #expect(copy.ownFlow(assigned: "backend")?.slug == "backend")

        for assigned in [nil, "default", "gone"] {
            #expect(copy.ownFlow(assigned: assigned) == nil)
            #expect(copy.running(assigned: assigned) == copy.runnable(base))
        }
        #expect(FlowsCopy.empty.running(assigned: nil) == nil)
    }

    @Test("Two rules of one name both apply, and the session's rules hold both, Default's first")
    func rulesStack() throws {
        let base = Flow(slug: "default", name: "Default", lines: [Self.rule])
        let theirs = FlowLine(FlowPlace(kind: .rule, name: "tests-first"), text: "Run the tests first.")
        let copy = FlowsCopy(
            flows: [base, Flow(slug: "backend", name: "Backend", lines: [theirs])],
            awaiting: [],
            defaultFlow: nil
        )
        #expect(copy.running(assigned: "backend")?.lines == [Self.rule, theirs])
        let text = try #require(copy.rulesContext(assigned: "backend", agent: .claude, limit: 10_000)?.text)
        #expect(text.hasPrefix("Rules of the Drakkar flow \"Default + Backend\" for this project"))
        let first = try #require(text.firstRange(of: "Write the test first."))
        let second = try #require(text.firstRange(of: "Run the tests first."))
        #expect(first.lowerBound < second.lowerBound)
    }

    @Test("A skill of one name: the project's takes the place of the default's, while it works")
    func sameSkillGoesToTheProject() {
        let base = Flow(slug: "default", name: "Default", lines: [Self.skill("release", body: "Default's.")])
        let theirs = Self.skill("release", body: "The project's.")
        var copy = FlowsCopy(
            flows: [base, Flow(slug: "backend", name: "Backend", lines: [theirs])],
            awaiting: [],
            defaultFlow: nil
        )
        #expect(copy.running(assigned: "backend")?.lines == [theirs])

        // Waiting for Allow, it reaches no session: the default's stays.
        copy = FlowsCopy(
            flows: copy.flows,
            awaiting: [FlowLineRef(flow: "backend", line: theirs.id)],
            defaultFlow: nil
        )
        let running = copy.running(assigned: "backend")
        #expect(running?.lines.filter(\.enabled).map(\.text) == ["Default's."])
    }

    @Test("One agent's skill of the project takes the place of the default's for that agent only")
    func ownSkillOfOneAgent() {
        let shared = Self.skill("deploy", body: "Every agent's.")
        let own = Self.skill("deploy", body: "Its own.", agent: .claude)
        func running(base: FlowLine, own: FlowLine) -> Flow? {
            FlowsCopy(
                flows: [
                    Flow(slug: "default", name: "Default", lines: [base]),
                    Flow(slug: "backend", name: "Backend", lines: [own]),
                ],
                awaiting: [],
                defaultFlow: nil
            ).running(assigned: "backend")
        }
        let theirs = running(base: shared, own: own)
        #expect(theirs?.working(for: .claude) == [own])
        #expect(theirs?.working(for: .shell) == [shared])
        // What the project gives every agent takes the place of what one had.
        #expect(running(base: own, own: shared)?.lines == [shared])
    }

    @Test("Two hooks of one name are one: the project's while it runs, else the default's")
    func oneName() {
        let base = [Self.hook("status", "a"), FlowLine(FlowPlace(kind: .rule, name: "status"), text: "Default.")]
        func running(_ own: [FlowLine], awaiting: Set<FlowLineRef> = []) -> [FlowLine] {
            let copy = FlowsCopy(
                flows: [
                    Flow(slug: "default", name: "Default", lines: base),
                    Flow(slug: "backend", name: "Backend", lines: own),
                ],
                awaiting: awaiting,
                defaultFlow: nil
            )
            return copy.running(assigned: "backend")?.lines.filter(\.enabled) ?? []
        }
        // A hook does not take the place of a rule.
        let theirs = Self.hook("status", "b")
        #expect(running([theirs]) == [base[1], theirs])
        #expect(running([theirs], awaiting: [FlowLineRef(flow: "backend", line: theirs.id)]) == base)
        var off = theirs
        off.enabled = false
        #expect(running([off]) == base)
    }

    @Test("The version is the same for the same flows, whatever order the waiting lines come in, and new for others")
    func version() throws {
        let waiting: Set = [
            FlowLineRef(flow: "work", line: Self.check.id), FlowLineRef(flow: "work", line: Self.planned.id),
        ]
        let one = FlowsCopy(flows: [Self.first, Self.work], awaiting: waiting, defaultFlow: "work")
        let two = FlowsCopy(flows: [Self.first, Self.work], awaiting: waiting, defaultFlow: "work")
        #expect(one.version == two.version)
        #expect(one.version.count == 64)
        #expect(FlowsCopy(flows: [Self.first, Self.work], awaiting: [], defaultFlow: "work").version != one.version)
        #expect(FlowsCopy(flows: [Self.first, Self.work], awaiting: waiting, defaultFlow: nil).version != one.version)
    }

    @Test("A copy goes through JSON whole: every kind of line, groups, requests and a file's bytes")
    func roundTrip() throws {
        var work = Self.work
        var lost = FlowLine(FlowPlace(agent: .claude, kind: .subagent, name: "reviewer"), enabled: false, text: "R.")
        lost.lost = .handTo
        work.lines.append(lost)
        var changed = Self.check
        changed.about = "Says"
        let request = FlowRequest(
            by: AgentChangeAuthor(agent: .claude, place: "app", savedAt: Date(timeIntervalSince1970: 0)),
            FlowLineChange(flow: "work", line: changed.id, kind: .save(FlowLineEdit(from: Self.check, to: changed)))
        )
        let copy = FlowsCopy(
            flows: [work],
            awaiting: [FlowLineRef(flow: "work", line: lost.id)],
            defaultFlow: "work",
            requests: [request]
        )
        let decoded = try JSONDecoder().decode(FlowsCopy.self, from: JSONEncoder().encode(copy))
        #expect(decoded == copy)
        #expect(decoded.version == copy.version)
        // As an event's payload.
        #expect(try JSONValue(encoding: copy).decode(FlowsCopy.self) == copy)
    }
}
