import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The plugins this Mac's host builds of the app's flows: they hold only the lines that may run now.
@Suite("Flow plugins through this Mac's host")
@MainActor
struct FlowPluginsThroughHostTests {
    private static let commit = FlowLine(
        id: "no-commit",
        title: "No commit without tests",
        kind: .toolCheck(FlowToolCheck(timing: .before, tools: "Bash: git commit*", action: .command("swift test")))
    )
    private static let lint = FlowLine(
        id: "lint",
        title: "Lint",
        kind: .toolCheck(FlowToolCheck(timing: .after, tools: "Edit", action: .command("lint \"$FILE\"")))
    )
    private static let built = FlowLine(
        id: "built",
        title: "Builds",
        kind: .roleDone(FlowRoleDone(role: "reviewer", command: "swift build"))
    )
    private static let reviewer = FlowLine(
        id: "reviewer",
        title: "Reviewer",
        kind: .role(FlowRole(callItFor: "Reviewing", instructions: "Review."))
    )
    private static let flow = Flow(slug: "default", name: "Default", lines: [commit, lint, built, reviewer])

    /// The ids of the lines whose command the plugin of the project at `root` holds, sorted.
    private static func checks(_ plugins: TestFlowPlugins, of root: URL) -> [String] {
        let folder = plugins.builtFolder(of: root)?.appending(path: "checks").path(percentEncoded: false) ?? ""
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return files.filter { !$0.contains(".") }.sorted()
    }

    @Test("Lines waiting for Allow are left out of the plugin, and in it again after the Allow")
    func skipsAwaiting() async throws {
        let store = FakeFlowStore([Self.flow])
        let plugins = TestFlowPlugins()
        let harness = Harness(flowStore: store, flowPlugins: plugins)
        _ = await harness.open()
        let checks = { Self.checks(plugins, of: harness.root) }
        #expect(await eventually { checks() == ["built", "lint", "no-commit"] })
        store.setAwaitingApproval([FlowLineRef(flow: "default", line: "no-commit")])
        #expect(await eventually { checks() == ["built", "lint"] })
        // The source flow keeps the line on: only the built plugin leaves it out.
        #expect(harness.store.flows.flow("default")?.line("no-commit")?.enabled == true)

        store.setAwaitingApproval([])
        #expect(await eventually { checks() == ["built", "lint", "no-commit"] })
    }

    @Test("A set that is off leaves its skill, role, hooks and its role's finishing check out of the plugin")
    func setOff() async throws {
        var flow = Self.flow
        flow.sets = [FlowSet(id: "planning", name: "Planning", enabled: false)]
        flow.lines[0].set = "planning"
        flow.lines[3].set = "planning"
        flow.lines.append(
            FlowLine(
                id: "plan",
                title: "Plan",
                set: "planning",
                kind: .skill(FlowSkill(name: "plan", when: "Before work", body: "Plan."))
            )
        )
        let plugins = TestFlowPlugins()
        let harness = Harness(flowStore: FakeFlowStore([flow]), flowPlugins: plugins)
        _ = await harness.open()
        #expect(await eventually { Self.checks(plugins, of: harness.root) == ["lint"] })
        #expect(plugins.file("skills/plan/SKILL.md", of: harness.root) == nil)
        #expect(plugins.file("agents/reviewer.md", of: harness.root) == nil)
        // The page still sees each line's own switch.
        #expect(harness.store.flows.flow("default")?.line("plan")?.enabled == true)
    }

    @Test("A role turned off takes its finishing check with it; a line with a setting no agent has is left out")
    func roleOffAndRetired() async throws {
        var flow = Self.flow
        flow.lines[3].enabled = false
        flow.lines[0].setBlocking(.once)
        let plugins = TestFlowPlugins()
        let harness = Harness(flowStore: FakeFlowStore([flow]), flowPlugins: plugins)
        _ = await harness.open()
        #expect(await eventually { Self.checks(plugins, of: harness.root) == ["lint"] })
    }
}
