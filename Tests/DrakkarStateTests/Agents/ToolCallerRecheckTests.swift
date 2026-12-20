import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The projects' workspace settings on the disk, whose reads wait while the test holds them.
private final class HeldSettingsReads: WorkspaceSettingsStore {
    private let disk = WorkspaceSettingsDisk(log: DrakkarLog.silent)
    private let state = Mutex<(held: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    /// The reads waiting now.
    var waiting: Int { state.withLock { $0.waiting.count } }

    func hold() {
        state.withLock { $0.held = true }
    }

    func release() {
        let waiting = state.withLock { state in
            state.held = false
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    func files(of project: URL, copyListFiles: [String]) async throws -> WorkspaceSettingsFiles {
        await withCheckedContinuation { continuation in
            let held = state.withLock { state in
                if state.held { state.waiting.append(continuation) }
                return state.held
            }
            if !held { continuation.resume() }
        }
        return await disk.files(of: project, copyListFiles: copyListFiles)
    }

    func write(_ write: WorkspaceConfigWrite, in project: URL) async throws -> Data? {
        try await disk.write(write, in: project)
    }

    func excludedDrakkarFolder(excludeFile: URL) async throws -> ExcludedDrakkarFolder {
        await disk.excludedDrakkarFolder(excludeFile: excludeFile)
    }

    func edit(_ edit: ExcludeEdit, excludeFile: URL) async throws {
        try await disk.edit(edit, excludeFile: excludeFile)
    }

    func copyMatches(_ patterns: [String], in project: URL) async throws -> [String: CopyMatch] {
        await disk.copyMatches(patterns, in: project)
    }

    func drakkarFolderFiles(in project: URL) async throws -> [String] {
        await disk.drakkarFolderFiles(in: project)
    }

    func notCopied(in project: URL, copy: [String]) async throws -> [NotCopiedEntry] {
        await disk.notCopied(in: project, copy: copy)
    }

    func visibleToGit(_ paths: [String], in project: URL) async throws -> Set<String> {
        await disk.visibleToGit(paths, in: project)
    }
}

/// A tool reads the workspace settings again before it acts; a pane closed meanwhile no longer acts (CONC-5).
@Suite("A tool's caller after the settings are read", .hangGuard)
@MainActor
struct ToolCallerRecheckTests {
    private struct Setup {
        let harness: Harness
        let reads: HeldSettingsReads
        let project: ProjectStore
        let tab: TabModel
        let agent: String
    }

    private func open() async throws -> Setup {
        let reads = HeldSettingsReads()
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]), workspaceSettings: reads)
        let project = await harness.open()
        let tab = project.tabState.addTab(in: project.workspaces[0].path, kind: .shell, start: nil)
        let agent = try #require(tab.orderedPanes.first?.agentID)
        return Setup(harness: harness, reads: reads, project: project, tab: tab, agent: agent)
    }

    /// Runs `call` while the settings reads are held, closes the caller's tab once the call reads them, and lets
    /// the reads go on.
    private func closingMidCall(
        _ setup: Setup,
        _ call: @escaping @MainActor () async -> MCPToolResult
    ) async -> MCPToolResult {
        setup.reads.hold()
        let answer = Task { await call() }
        #expect(await eventually { setup.reads.waiting > 0 })
        setup.project.tabState.removeTab(setup.tab)
        setup.reads.release()
        return await answer.value
    }

    @Test("A workspace tool whose pane closed while the settings were read gets no answer for it")
    func workspaceTool() async throws {
        let setup = try await open()
        let broker = AgentWorkspaceBroker(app: setup.harness.store)
        let result = await closingMidCall(setup) {
            await broker.call(tool: DrakkarMCPTools.workspaceInfo, arguments: [:], agentID: setup.agent)
        }
        #expect(result.isError)
        #expect(result.text == "Drakkar has no pane \(setup.agent); this agent cannot use Drakkar's tools.")
    }

    @Test("A workspace settings tool whose pane closed while the settings were read gets no answer for it")
    func settingsTool() async throws {
        let setup = try await open()
        let workspaces = AgentWorkspaceBroker(app: setup.harness.store)
        let broker = WorkspaceSettingsToolBroker(app: setup.harness.store, workspaces: workspaces)
        let result = await closingMidCall(setup) {
            await broker.call(
                tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                arguments: ["setup": "make up"],
                agentID: setup.agent
            )
        }
        #expect(result.isError)
        #expect(result.text == "Drakkar has no pane \(setup.agent); this agent cannot use Drakkar's tools.")
    }

    @Test("A tab in no copy the project lists, as of a gone workspace, is not main's: no workspace tool, no words")
    func unlistedFolderIsNotMain() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        let gone = project.project.root.deletingLastPathComponent().appending(path: "gone", directoryHint: .isDirectory)
        let tab = project.tabState.addTab(in: gone, kind: .shell, start: nil)
        let agent = try #require(tab.orderedPanes.first?.agentID)
        let broker = AgentWorkspaceBroker(app: harness.store)
        let listed = await harness.store.toolList(forAgent: agent)
        #expect(listed.instructions == nil, "\(listed.instructions ?? "none")")
        let names = listed.tools.map(\.name)
        #expect(names.contains(FlowMCPTools.flowsList) && DrakkarMCPTools.names.isDisjoint(with: names), "\(names)")
        let result = await broker.call(tool: DrakkarMCPTools.listWorkspaces, arguments: [:], agentID: agent)
        #expect(result.isError)
        #expect(result.text.contains("which is no workspace \(project.project.name) lists any more"))
    }
}
