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
        let running = copy.running(assigned: "work")
        #expect(running?.line("no-commit")?.enabled == false)
        #expect(running?.line("plan")?.enabled == false)
        #expect(running?.line("tests-first") == Self.rule)
        let rules = copy.rulesContext(assigned: "work", limit: 10_000)?.text ?? ""
        #expect(rules.contains("Write the test first."))
        #expect(!rules.contains("Plan first."))
        // The copy itself keeps every line as the Mac has it.
        #expect(copy.flow("work")?.line("no-commit")?.enabled == true)
    }

    static func skill(_ name: String, body: String, id: String? = nil) -> FlowLine {
        FlowLine(id: id ?? name, title: name, kind: .skill(FlowSkill(name: name, when: "Always", body: body)))
    }

    static func command(_ id: String, _ text: String) -> FlowLine {
        FlowLine(id: id, title: id, kind: .messageCommand(FlowCommand(command: text)))
    }

    @Test("A project runs the default flow with its own flow added; on the default alone it runs only that")
    func runningAddsTheOwnFlow() {
        let base = Flow(slug: "default", name: "Default", lines: [Self.rule, Self.skill("lint", body: "Lint.")])
        let own = Flow(
            slug: "backend",
            name: "Backend",
            lines: [FlowLine(id: "small-commits", title: "Small", kind: .rule(text: "Commit small.")), Self.planned],
            sets: [FlowSet(id: "planning", name: "Planning", enabled: true)]
        )
        let copy = FlowsCopy(flows: [base, own], awaiting: [], defaultFlow: nil)

        let running = copy.running(assigned: "backend")
        #expect(running?.slug == "backend")
        #expect(running?.name == "Default + Backend")
        #expect(running?.lines.map(\.id) == ["tests-first", "lint", "small-commits", "plan"])
        // Out of its set, a line works as its own flow made it.
        #expect(running?.line("plan")?.enabled == true)
        #expect(running?.line("plan")?.set == nil)
        #expect(running.map { $0.runnable } == running)
        #expect(copy.ownFlow(assigned: "backend")?.slug == "backend")

        for assigned in [nil, "default", "gone"] {
            #expect(copy.ownFlow(assigned: assigned) == nil)
            #expect(copy.running(assigned: assigned) == copy.runnable(base))
        }
        #expect(FlowsCopy.empty.running(assigned: nil) == nil)
    }

    @Test("Two rules of one id both apply, and the session's rules hold both, Default's first")
    func rulesStack() throws {
        let base = Flow(slug: "default", name: "Default", lines: [Self.rule])
        let theirs = FlowLine(id: "tests-first", title: "Tests first", kind: .rule(text: "Run the tests first."))
        let copy = FlowsCopy(
            flows: [base, Flow(slug: "backend", name: "Backend", lines: [theirs])],
            awaiting: [],
            defaultFlow: nil
        )
        #expect(copy.running(assigned: "backend")?.lines == [Self.rule, theirs])
        let text = try #require(copy.rulesContext(assigned: "backend", limit: 10_000)?.text)
        #expect(text.hasPrefix("Rules of the Drakkar flow \"Default + Backend\" for this project"))
        let first = try #require(text.firstRange(of: "Write the test first."))
        let second = try #require(text.firstRange(of: "Run the tests first."))
        #expect(first.lowerBound < second.lowerBound)
    }

    @Test("A skill of one name: the project's takes the place of the default's, while it works")
    func sameSkillGoesToTheProject() {
        let base = Flow(slug: "default", name: "Default", lines: [Self.skill("release", body: "Default's.")])
        // Another id, the same name: both would be skills/release.
        let theirs = Self.skill("release", body: "The project's.", id: "ship")
        var copy = FlowsCopy(
            flows: [base, Flow(slug: "backend", name: "Backend", lines: [theirs])],
            awaiting: [],
            defaultFlow: nil
        )
        #expect(copy.running(assigned: "backend")?.lines == [theirs])

        // Waiting for Allow, it reaches no session: the default's stays.
        copy = FlowsCopy(
            flows: copy.flows,
            awaiting: [FlowLineRef(flow: "backend", line: "ship")],
            defaultFlow: nil
        )
        let running = copy.running(assigned: "backend")
        #expect(running?.lines.filter(\.enabled).map(\.id) == ["release"])
    }

    @Test("A skill the agent calls by a command's name: the project's \"when the task fits\" rule takes its place")
    func sameCommandGoesToTheProject() {
        let base = Flow(slug: "default", name: "Default", lines: [Self.skill("deploy", body: "Deploy.")])
        let theirs = FlowLine(id: "deploy", title: "Deploy", kind: .ruleWhenFits(when: "Deploying", text: "Ask first."))
        let role = FlowLine(id: "reviewer", title: "R", kind: .role(FlowRole(callItFor: "Review", instructions: "A")))
        var ownRole = role
        ownRole.kind = .role(FlowRole(callItFor: "Review", instructions: "B"))
        let copy = FlowsCopy(
            flows: [
                Flow(slug: "default", name: "Default", lines: base.lines + [role]),
                Flow(slug: "backend", name: "Backend", lines: [theirs, ownRole]),
            ],
            awaiting: [],
            defaultFlow: nil
        )
        #expect(copy.running(assigned: "backend")?.lines == [theirs, ownRole])
    }

    @Test("Two checks of one id are one: the project's while it runs, else the default's")
    func oneID() {
        let rule = { (text: String) in FlowLine(id: "status", title: "Status", kind: .rule(text: text)) }
        let base = [Self.command("status", "git status"), rule("Default.")]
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
        // A check does not take the place of a rule.
        let theirs = Self.command("status", "swift build")
        #expect(running([theirs]) == [base[1], theirs])
        #expect(running([theirs], awaiting: [FlowLineRef(flow: "backend", line: "status")]) == base)
        var off = theirs
        off.enabled = false
        #expect(running([off]) == base)
        var retired = FlowLine(
            id: "status",
            title: "Status",
            kind: .finishCheck(FlowFinishCheck(action: .command("x")))
        )
        retired.setBlocking(.once)
        #expect(running([retired]) == base)
    }

    @Test("Imported plugins: the project's flow's first, so a name both link goes to the project's")
    func pluginLinks() {
        let mine = FlowPluginLink(name: "tools", folder: URL(filePath: "/imported/tools@a"))
        let theirs = FlowPluginLink(name: "tools", folder: URL(filePath: "/imported/tools@b"))
        let copy = FlowsCopy(
            flows: [Flow(slug: "default", name: "Default"), Flow(slug: "backend", name: "Backend")],
            awaiting: [],
            defaultFlow: nil,
            plugins: ["default": [mine], "backend": [theirs]]
        )
        #expect(copy.runningPluginLinks(assigned: "backend") == [theirs, mine])
        #expect(copy.runningPluginLinks(assigned: nil) == [mine])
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
            FlowLine(
                id: "once",
                title: "Once",
                kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Edit", action: .command("x"), blocking: .once))
            ),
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

    @Test("A check that always blocks goes without `blocking`, and one written before it reads as always blocking")
    func blockingOnTheWire() throws {
        let check = FlowFinishCheck(action: .command("swift test"))
        let json = try #require(String(bytes: JSONEncoder().encode(check), encoding: .utf8))
        #expect(!json.contains("blocking"))
        let older = Data(#"{"condition":"always","action":{"command":{"_0":"swift test"}},"timeLimit":120}"#.utf8)
        #expect(try JSONDecoder().decode(FlowFinishCheck.self, from: older) == check)
        let tool = Data(#"{"timing":"before","tools":"Edit","action":{"reminder":{"_0":"x"}},"timeLimit":120}"#.utf8)
        #expect(try JSONDecoder().decode(FlowToolCheck.self, from: tool).blocking == .always)
    }

    @Test("A time limit too large for a duration fails the decode instead of trapping")
    func hugeTimeLimit() {
        let huge = Data(#"{"condition":"always","action":{"command":{"_0":"swift test"}},"timeLimit":1e300}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(FlowFinishCheck.self, from: huge) }
    }
}
