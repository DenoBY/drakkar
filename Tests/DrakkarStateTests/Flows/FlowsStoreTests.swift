import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Flows in memory; every change is streamed like the file store streams edits.
final class FakeFlowStore: FlowStore, Sendable {
    private let state: Mutex<FlowSnapshot>
    private let listeners = Mutex<[AsyncStream<FlowSnapshot>.Continuation]>([])
    /// Approval keys, when the store keeps approvals as the file store does; `nil` leaves
    /// `awaitingApproval` to ``setAwaitingApproval(_:)``.
    private let approvals: Mutex<Set<String>?>
    /// The agent that wrote each unapproved text, by approval key, when approvals are kept.
    private let authors = Mutex<[String: String]>([:])

    /// - Parameters:
    ///   - flows: The flows at start; every line counts as approved.
    ///   - tracksApprovals: Keeps approvals as the file store does: a line saved without the user's
    ///     approval that runs something waits for Allow.
    init(_ flows: [Flow], tracksApprovals: Bool = false) {
        state = Mutex(FlowSnapshot(flows: flows))
        let keys = flows.flatMap { flow in flow.lines.compactMap { FlowApprovals.key(for: $0, inFlow: flow.slug) } }
        approvals = Mutex(tracksApprovals ? Set(keys) : nil)
    }

    /// Replaces the flows, as a hand edit in `flows/` would.
    func replace(_ flows: [Flow]) {
        let approved = approvals.withLock { $0 }
        let writers = authors.withLock { $0 }
        let snapshot = state.withLock { state in
            state.flows = flows
            if let approved {
                var awaiting: Set<FlowLineRef> = []
                var changedBy: [FlowLineRef: String] = [:]
                for flow in flows {
                    for line in flow.lines {
                        guard let key = FlowApprovals.key(for: line, inFlow: flow.slug), !approved.contains(key)
                        else { continue }
                        let ref = FlowLineRef(flow: flow.slug, line: line.id)
                        awaiting.insert(ref)
                        changedBy[ref] = writers[key]
                    }
                }
                state.awaitingApproval = awaiting
                state.changedBy = changedBy
            }
            return state
        }
        for listener in listeners.withLock({ $0 }) { listener.yield(snapshot) }
    }

    private func approve(_ line: FlowLine, in flow: String) {
        guard let key = FlowApprovals.key(for: line, inFlow: flow) else { return }
        approvals.withLock { _ = $0?.insert(key) }
    }

    /// Marks lines as waiting for Allow, as a command changed outside Drakkar would.
    func setAwaitingApproval(_ refs: Set<FlowLineRef>) {
        let snapshot = state.withLock { state in
            state.awaitingApproval = refs
            return state
        }
        for listener in listeners.withLock({ $0 }) { listener.yield(snapshot) }
    }

    func load() async -> FlowSnapshot { state.withLock { $0 } }

    func snapshots() async -> AsyncStream<FlowSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: FlowSnapshot.self)
        listeners.withLock { $0.append(continuation) }
        continuation.yield(state.withLock { $0 })
        return stream
    }

    func saveLine(_ line: FlowLine, in flow: String, approvedByUser: Bool, changedBy author: FlowChange?)
        async throws(FlowStoreError)
    {
        if approvedByUser {
            approve(line, in: flow)
        } else if let author {
            if case .agent = author, let before = state.withLock({ $0.flow(flow) }) {
                var after = before
                Self.put(line, in: &after)
                withdrawAllow(of: after.needsAllowAgain(from: before), in: flow, by: author)
            }
            if let key = FlowApprovals.key(for: line, inFlow: flow) {
                authors.withLock { $0[key] = author.mark }
            }
        }
        try change(flow) { Self.put(line, in: &$0) }
    }

    /// As the file store: a line an agent makes work or armed, by any route, waits for Allow again.
    private func withdrawAllow(of lines: [FlowLine], in flow: String, by author: FlowChange) {
        for line in lines {
            guard let key = FlowApprovals.key(for: line, inFlow: flow) else { continue }
            approvals.withLock { _ = $0?.remove(key) }
            authors.withLock { $0[key] = author.mark }
        }
    }

    private static func put(_ line: FlowLine, in flow: inout Flow) {
        if let index = flow.lines.firstIndex(where: { $0.id == line.id }) {
            flow.lines[index] = line
        } else {
            flow.lines.append(line)
        }
    }

    private static func put(_ set: FlowSet, in flow: inout Flow) {
        if let index = flow.sets.firstIndex(where: { $0.id == set.id }) {
            flow.sets[index] = set
        } else {
            flow.sets.append(set)
        }
    }

    func saveSet(_ set: FlowSet, in flow: String, changedBy author: FlowChange?) async throws(FlowStoreError) {
        var set = set
        if let author, case .agent = author, let before = state.withLock({ $0.flow(flow) }) {
            if before.set(set.id)?.enabled == false { set.enabled = false }
            var after = before
            Self.put(set, in: &after)
            withdrawAllow(of: after.needsAllowAgain(from: before), in: flow, by: author)
        }
        try change(flow) { Self.put(set, in: &$0) }
    }

    func deleteSet(_ id: String, in flow: String, keepLines: Bool) async throws(FlowStoreError) {
        try change(flow) { flow in
            guard let set = flow.set(id) else { return }
            let members = Set(flow.lines.filter { flow.setOf($0) == id }.map(\.id))
            if keepLines {
                for index in flow.lines.indices where members.contains(flow.lines[index].id) {
                    flow.lines[index].set = nil
                    flow.lines[index].enabled = flow.lines[index].enabled && set.enabled
                }
            } else {
                flow.lines.removeAll { members.contains($0.id) }
            }
            flow.sets.removeAll { $0.id == id }
        }
    }

    func approveLine(_ id: String, in flow: String, as shown: FlowLine) async throws(FlowStoreError) {
        guard approvals.withLock({ $0 != nil }), let line = state.withLock({ $0.flow(flow)?.line(id) }) else { return }
        guard FlowApprovals.key(for: line, inFlow: flow) == FlowApprovals.key(for: shown, inFlow: flow) else {
            throw .changedSince(flow: flow, line: id)
        }
        approve(line, in: flow)
        replace(state.withLock { $0.flows })
    }

    func deleteLine(_ id: String, in flow: String) async throws(FlowStoreError) {
        try change(flow) { $0.lines.removeAll { $0.id == id } }
    }

    func createFlow(named name: String, avoiding reserved: Set<String>) async throws(FlowStoreError) -> String {
        let slug = FlowSlug.make(from: name, taken: reserved, fallback: "flow")
        replace(state.withLock { $0.flows } + [Flow(slug: slug, name: name)])
        return slug
    }

    func renameFlow(_ flow: String, to name: String) async throws(FlowStoreError) {
        try change(flow) { $0.name = name }
    }

    func duplicateFlow(_ flow: String, named name: String, avoiding reserved: Set<String>)
        async throws(FlowStoreError) -> String
    {
        guard var copy = state.withLock({ $0.flow(flow) }) else { throw .noSuchFlow(flow) }
        copy.slug = FlowSlug.make(from: name, taken: reserved, fallback: "flow")
        copy.name = name
        replace(state.withLock { $0.flows } + [copy])
        return copy.slug
    }

    func deleteFlow(_ flow: String) async throws(FlowStoreError) {
        replace(state.withLock { $0.flows }.filter { $0.slug != flow })
    }

    func history(of id: String, in flow: String) async -> [FlowLineVersion] { [] }

    private func change(_ slug: String, _ edit: (inout Flow) -> Void) throws(FlowStoreError) {
        var flows = state.withLock { $0.flows }
        guard let index = flows.firstIndex(where: { $0.slug == slug }) else { throw .noSuchFlow(slug) }
        edit(&flows[index])
        replace(flows)
    }
}

/// Plugin folders in memory: which flow each project's folder points at.
final class FakeFlowPlugins: FlowPlugins, Sendable {
    /// Each linked project's flow, by root path without a trailing slash.
    let links = Mutex<[String: String]>([:])
    /// How many syncs ran.
    let syncs = Mutex(0)

    nonisolated func projectFolder(forProject root: URL) -> URL {
        URL(filePath: "/flow-plugins/projects" + Self.key(root), directoryHint: .isDirectory)
    }

    func sync(flows: [Flow], projects: [FlowPluginProject]) async -> Set<URL> {
        syncs.withLock { $0 += 1 }
        let slugs = Set(flows.map(\.slug))
        var linked: Set<URL> = []
        links.withLock { links in
            for project in projects {
                if let flow = project.flow, slugs.contains(flow) {
                    links[Self.key(project.root)] = flow
                    linked.insert(project.root)
                } else {
                    links[Self.key(project.root)] = nil
                }
            }
        }
        return linked
    }

    func useHookEndpoint(_ endpoint: HookEndpoint) async {}

    /// The flow the folder of the project at `root` points at.
    @MainActor func flow(of root: URL) -> String? {
        links.withLock { $0[PathKey.normalized(root)] }
    }

    private static func key(_ root: URL) -> String {
        let path = root.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

@Suite("Flows store")
@MainActor
struct FlowsStoreTests {
    static let rule = FlowLine(id: "tests-first", title: "Tests first", kind: .rule(text: "Write the test first."))
    static let reviewer = FlowLine(
        id: "reviewer",
        title: "Reviewer",
        kind: .role(FlowRole(callItFor: "Reviewing the diff", instructions: "List real problems."))
    )
    static let flows = [
        Flow(slug: "default", name: "Default", lines: [rule]),
        Flow(slug: "work", name: "Work", lines: [reviewer]),
    ]

    @Test("A project follows the default flow until it names one; a slug that names no flow falls back")
    func mapping() async {
        let harness = Harness(flowStore: FakeFlowStore(Self.flows))
        _ = await harness.open()
        let flows = harness.store.flows
        let root = harness.root
        #expect(flows.isLoaded)
        #expect(flows.flows.map(\.slug) == ["default", "work"])
        #expect(flows.defaultFlow?.slug == "default")
        #expect(flows.assignedFlow(forProject: root) == nil)
        #expect(flows.flow(forProject: root)?.slug == "default")

        flows.setFlow("work", forProject: root)
        #expect(flows.assignedFlow(forProject: root) == "work")
        #expect(flows.flow(forProject: root)?.slug == "work")
        #expect(harness.store.preferences(for: root).flow == "work")

        flows.setFlow("gone", forProject: root)
        #expect(flows.flow(forProject: root)?.slug == "default")

        flows.setFlow(nil, forProject: root)
        await flows.setDefaultFlow("work")
        #expect(harness.store.settings.defaultFlow == "work")
        #expect(flows.flow(forProject: root)?.slug == "work")

        await flows.setDefaultFlow("gone")
        #expect(flows.defaultFlow?.slug == "default")
    }

    @Test("Changes go through the flow store; deleting a flow sends its projects back to the default")
    func changes() async throws {
        let store = FakeFlowStore(Self.flows)
        let harness = Harness(flowStore: store)
        _ = await harness.open()
        let flows = harness.store.flows
        try await flows.saveLine(Self.rule, in: "work", approvedByUser: true)
        #expect(flows.flow("work")?.lines.map(\.id) == ["reviewer", "tests-first"])
        let copy = try await flows.duplicateFlow("work", named: "Work copy")
        #expect(flows.flow(copy)?.lines.count == 2)
        flows.setFlow(copy, forProject: harness.root)
        try await flows.deleteFlow(copy)
        #expect(flows.flow(copy) == nil)
        #expect(flows.assignedFlow(forProject: harness.root) == nil)

        store.replace([Flow(slug: "default", name: "Default")])
        #expect(await eventually { flows.flows.count == 1 })
        await #expect(throws: FlowStoreError.noSuchFlow("x")) {
            try await Harness().store.flows.deleteLine("a", in: "x")
        }
    }

    @Test("A new flow never takes a slug a project or the default setting still names after its flow went")
    func namedSlugsStayFree() async throws {
        let harness = Harness(flowStore: FakeFlowStore(Self.flows))
        _ = await harness.open()
        let flows = harness.store.flows
        flows.setFlow("strict", forProject: harness.root)
        await flows.setDefaultFlow("gone")

        #expect(try await flows.createFlow(named: "Strict") == "strict-2")
        #expect(try await flows.duplicateFlow("work", named: "Gone") == "gone-2")
        #expect(flows.assignedFlow(forProject: harness.root) == "strict")
        #expect(try await flows.createFlow(named: "Fresh") == "fresh")
    }

    @Test("claude starts with the project's plugin folder; a change of flow relinks it")
    func pluginFolder() async throws {
        let plugins = FakeFlowPlugins()
        let harness = Harness(flowStore: FakeFlowStore(Self.flows), flowPlugins: plugins)
        let project = await harness.open()
        let folder = plugins.projectFolder(forProject: URL(filePath: PathKey.normalized(harness.root)))
            .path(percentEncoded: false)

        let pane = project.newTab(.claude).orderedPanes.first
        #expect(await eventually { pane?.command != nil })
        #expect(pane?.command?.command?.contains("--plugin-dir \(folder)") == true)
        #expect(plugins.flow(of: harness.root) == "default")

        harness.store.flows.setFlow("work", forProject: harness.root)
        #expect(await eventually { plugins.flow(of: harness.root) == "work" })

        let shell = project.newTab(.shell).orderedPanes.first
        #expect(shell?.command?.environment["DRAKKAR_FLOW_PLUGINS"] == folder)
    }

    @Test("A claude in a linked project starts without waiting for another sync")
    func linkedStartsAtOnce() async throws {
        let plugins = FakeFlowPlugins()
        let harness = Harness(flowStore: FakeFlowStore(Self.flows), flowPlugins: plugins)
        let project = await harness.open()
        let first = project.newTab(.claude).orderedPanes.first
        #expect(await eventually { first?.command != nil })
        let syncs = plugins.syncs.withLock { $0 }

        let second = project.newTab(.claude).orderedPanes.first
        #expect(await eventually { second?.command != nil })
        #expect(second?.command?.command?.contains("--plugin-dir") == true)
        #expect(plugins.syncs.withLock { $0 } == syncs)
    }

    @Test("With no flow left the project's folder is unlinked and claude starts without --plugin-dir")
    func noFlowLeft() async throws {
        let store = FakeFlowStore(Self.flows)
        let plugins = FakeFlowPlugins()
        let harness = Harness(flowStore: store, flowPlugins: plugins)
        let project = await harness.open()
        let first = project.newTab(.claude).orderedPanes.first
        #expect(await eventually { first?.command != nil })
        #expect(plugins.flow(of: harness.root) == "default")

        store.replace([])
        #expect(await eventually { harness.store.flows.flows.isEmpty })
        #expect(await eventually { plugins.flow(of: harness.root) == nil })
        let pane = project.newTab(.claude).orderedPanes.first
        #expect(await eventually { pane?.command != nil })
        #expect(pane?.command?.command?.contains("--plugin-dir") == false)
    }

    @Test("Without flows claude gets no --plugin-dir and shells an empty folder variable")
    func noFlows() async {
        let harness = Harness()
        let project = await harness.open()
        let pane = project.newTab(.claude).orderedPanes.first
        #expect(await eventually { pane?.command != nil })
        #expect(pane?.command?.command?.contains("--plugin-dir") == false)
        #expect(project.newTab(.shell).orderedPanes.first?.command?.environment["DRAKKAR_FLOW_PLUGINS"] == "")
    }

    @Test("A session gets its flow's Always rules after the linked workspace's note; a subagent only the note")
    func sessionContext() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]), flowStore: FakeFlowStore(Self.flows))
        let project = await harness.open()
        let front = URL(filePath: "/projects/frontend/", directoryHint: .isDirectory)
        harness.store.links = [
            WorkspaceLink(
                name: "ws-3",
                branch: "feature/auth",
                primary: harness.root,
                members: [
                    WorkspaceLink.Member(projectRoot: harness.root, worktree: project.workspaces[0].path, base: "main"),
                    WorkspaceLink.Member(
                        projectRoot: front,
                        worktree: URL(filePath: "/links/ws-3/frontend/", directoryHint: .isDirectory),
                        base: "develop"
                    ),
                ]
            )
        ]
        let linked = try #require(
            project.addTab(in: project.workspaces[0].path, kind: .shell, start: nil).orderedPanes.first
        )
        let main = try #require(project.newTab(.shell).orderedPanes.first)
        let rules = """
            Rules of the Drakkar flow "Default" for this project; follow them.

            ## Tests first
            Write the test first.

            \(FlowRulesContext.toolsLine)
            """

        #expect(await harness.store.sessionStartContext(forAgent: main.agentID, event: .sessionStart) == rules)
        #expect(await harness.store.sessionStartContext(forAgent: main.agentID, event: .subagentStart) == nil)
        let session = await harness.store.sessionStartContext(forAgent: linked.agentID, event: .sessionStart)
        #expect(session?.hasPrefix("This is a linked workspace ws-3.") == true)
        #expect(session?.hasSuffix("\n\n" + rules) == true)
        let subagent = await harness.store.sessionStartContext(forAgent: linked.agentID, event: .subagentStart)
        #expect(subagent?.hasPrefix("This is a linked workspace ws-3.") == true)
        #expect(subagent?.contains("Tests first") == false)

        // A flow without Always rules still tells the session where its flow lives.
        harness.store.flows.setFlow("work", forProject: harness.root)
        #expect(
            await harness.store.sessionStartContext(forAgent: main.agentID, event: .sessionStart)
                == FlowRulesContext.toolsLine
        )
    }

    @Test("A session gets no Always rule of a set that is off, nor of a set the flow does not have")
    func sessionContextSkipsSetOff() async throws {
        var flow = Flow(slug: "default", name: "Default", lines: [Self.rule])
        flow.sets = [FlowSet(id: "planning", name: "Planning", enabled: false)]
        flow.lines.append(
            FlowLine(id: "plan-first", title: "Plan first", set: "planning", kind: .rule(text: "Plan first."))
        )
        flow.lines.append(FlowLine(id: "lost", title: "Lost", set: "gone", kind: .rule(text: "Lost rule.")))
        let harness = Harness(flowStore: FakeFlowStore([flow]))
        let project = await harness.open()
        let pane = try #require(project.newTab(.shell).orderedPanes.first)
        let context = try #require(
            await harness.store.sessionStartContext(forAgent: pane.agentID, event: .sessionStart)
        )
        #expect(context.contains("Tests first"))
        #expect(!context.contains("Plan first"))
        #expect(!context.contains("Lost rule"))
    }
}
