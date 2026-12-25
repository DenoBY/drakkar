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
    private static let commit = FlowLine.hook(
        "no-commit",
        at: "PreToolUse",
        matcher: "Bash",
        "sh test.sh",
        files: [.text("test.sh")]
    )
    private static let lint = FlowLine.hook(
        "lint",
        at: "PostToolUse",
        matcher: "Edit",
        "sh lint.sh",
        files: [.text("lint.sh")]
    )
    private static let reviewer = FlowLine.subagent("reviewer", "Review.")
    private static let flow = Flow(slug: "default", name: "Default", lines: [commit, lint, reviewer])

    /// The names of the hooks whose files the plugin of the project at `root` holds, sorted.
    private static func hooks(_ plugins: TestFlowPlugins, of root: URL) -> [String] {
        let folder = plugins.builtFolder(of: root)?.appending(path: "hooks").path(percentEncoded: false) ?? ""
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return files.filter { $0 != "hooks.json" }.sorted()
    }

    @Test("Lines waiting for Allow are left out of the plugin, and in it again after the Allow")
    func skipsAwaiting() async throws {
        let store = FakeFlowStore([Self.flow])
        let plugins = TestFlowPlugins()
        let harness = Harness(flowStore: store, flowPlugins: plugins)
        _ = await harness.open()
        let hooks = { Self.hooks(plugins, of: harness.root) }
        #expect(await eventually { hooks() == ["lint", "no-commit"] })
        #expect(plugins.file("hooks/hooks.json", of: harness.root)?.contains("PreToolUse") == true)
        store.setAwaitingApproval([FlowLineRef(flow: "default", line: Self.commit.id)])
        #expect(await eventually { hooks() == ["lint"] })
        #expect(plugins.file("hooks/hooks.json", of: harness.root)?.contains("PreToolUse") == false)
        // The source flow keeps the line on: only the built plugin leaves it out.
        #expect(harness.store.flows.flow("default")?.line(Self.commit.id)?.enabled == true)

        store.setAwaitingApproval([])
        #expect(await eventually { hooks() == ["lint", "no-commit"] })
    }

    @Test("A group that is off leaves its skill, subagent and hooks out of the plugin")
    func groupOff() async throws {
        var flow = Self.flow
        flow.groups = [FlowGroup(id: "planning", name: "Planning", enabled: false)]
        flow.lines[0].group = "planning"
        flow.lines[2].group = "planning"
        let plan = FlowLine.skill("plan", group: "planning", "Plan.")
        flow.lines.append(plan)
        let plugins = TestFlowPlugins()
        let harness = Harness(flowStore: FakeFlowStore([flow]), flowPlugins: plugins)
        _ = await harness.open()
        #expect(await eventually { Self.hooks(plugins, of: harness.root) == ["lint"] })
        #expect(plugins.file("skills/plan/SKILL.md", of: harness.root) == nil)
        #expect(plugins.file("agents/reviewer.md", of: harness.root) == nil)
        // The page still sees each line's own switch.
        #expect(harness.store.flows.flow("default")?.line(plan.id)?.enabled == true)
    }
}
