import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Times the Sessions list per key typed in its filter.
///
/// Run with `DRAKKAR_BENCH=1 swift test --filter SessionsBenchmarks`.
@MainActor
@Suite("Sessions benchmarks", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil))
struct SessionsBenchmarks {
    @Test("The list of 3000 sessions for one key")
    func listing() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "drakkar-bench-\(UUID().uuidString)")
        let root = base.appending(path: "project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let sessions = ListedSessions()
        let files = FakeFiles()
        files.add(root, .folder)
        let fake = FakeGit(root: root, repository: FakeRepository(workspaces: ["billing", "orders", "docs"]))
        let worktrees = FakeWorktrees(git: fake)
        let app = AppStore(
            services: StoreServices(
                git: MachineGit(git: fake, workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent)),
                worktrees: worktrees,
                adapters: AgentAdapterSet([
                    ClaudeAdapter(
                        locator: FakeLocator(),
                        writeHookFiles: { _, _ in ClaudeLaunchFiles(settings: URL(filePath: "/hooks.json")) }
                    )
                ]),
                hookServer: FakeHookServer(),
                sessions: sessions,
                settings: FakeSettings(),
                appState: FakeAppState(),
                notifier: FakeNotifier(),
                fileWatcher: FakeWatcher(),
                folderWatcher: FakeWatcher(),
                files: files,
                agentFiles: AgentFilesSync.onThisMac,
                environment: [:],
                inventory: FakeInventory(worktrees: worktrees),
                occupancy: FakeOccupancy(),
                commandLines: DarwinProcessTable(),
                leftBehind: MachineProcesses.onThisMac(),
                createFolder: { try FolderMaker().make(at: $0) }
            ),
            thisMac: .inProcess(),
            commandShortcut: { _, _ in nil }
        )
        let folders = [root] + ["billing", "orders", "docs", "gone"].map { root.appending(path: ".worktrees/\($0)") }
        let now = Date()
        sessions.summaries.withLock {
            $0 = (0..<3000).map { index in
                SessionSummary(
                    id: "\(index)",
                    agent: .claude,
                    cwd: folders[index % folders.count],
                    title: "Refactor the billing service and its tests, step \(index)",
                    titleSource: .generated,
                    branch: "feature/billing-\(index % 40)",
                    messageCount: 10,
                    startedAt: nil,
                    updatedAt: now.addingTimeInterval(-Double(index) * 1800),
                    isHeadless: false,
                    transcript: URL(filePath: "/t/\(index).jsonl")
                )
            }
        }
        await app.start(launchDirectory: nil)
        let project = await app.opened(root)
        let store = SessionsStore(project: project)
        store.resume()
        #expect(await eventually { store.summaries.count == 3000 })
        store.filter.text = "billing 1"
        SearchBenchmarks.measure("Sessions listing all at once, 3000 sessions", steps: 10) {
            _ = store.listing()
        }
        SearchBenchmarks.measure("Sessions rows read on the main actor per key, 3000 sessions", steps: 10) {
            _ = store.untimedRows()
        }
        store.pause()
    }
}
