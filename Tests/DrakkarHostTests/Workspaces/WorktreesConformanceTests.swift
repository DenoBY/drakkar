import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// `workspace.inventory`, `workspace.busy` and `workspace.processes.*`: what every host tells the same of a
/// repository's worktrees and the processes in them, on its own machine.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func worktreesWhenTheyWereMadeAndTheProcessesInThemAreToldByTheHost(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let fixture = try await repository(with: HostGitClient(client: client), on: host)
        let maker = HostWorkspaceMaker(client: client)
        let location = fixture.root.appending(path: "location", directoryHint: .isDirectory)
        let layout = try await maker.layout(
            for: fixture.repository,
            root: location,
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: fixture.repository,
            layout: layout,
            preferences: ProjectPreferences(root: fixture.repository),
            events: { _ in }
        )
        let worktrees = HostWorktrees(client: client)

        let inventory = try await worktrees.inventory(
            of: fixture.repository,
            inRepositoryFolder: ".worktrees",
            drakkarRoot: location
        )
        let entry = try #require(
            inventory.entries.first { $0.worktree.path.lastPathComponent == made.workspace.path.lastPathComponent }
        )
        // The gitdir is made with the worktree: its creation dates it, on Linux by the birth time.
        let madeAt = try #require(inventory.madeAt[entry.worktree.path])
        #expect(abs(madeAt.timeIntervalSinceNow) < 600)

        #if !canImport(DrakkarHostDarwin)
            // This Linux machine's engine in the tests has no table of processes.
            guard case .linuxStdio = kind else { return }
        #endif
        // A process the user left in the worktree, marked as an agent's are, outside the host's own processes.
        let pid = try await leftProcess(in: made.workspace.path, kind: kind, disk: fixture.disk)
        // Until its shell's fork runs `sleep`, the process is `sh`.
        #expect(
            await eventually(looks: 100, every: .milliseconds(100)) {
                let busy = await worktrees.busyReasons(of: inventory.entries, own: .ignored)
                return busy[entry.worktree.path]?.contains(.process(pid: pid, name: "sleep")) == true
            }
        )
        #expect(await worktrees.runningProcesses(among: [pid, Int32.max]) == [pid])
        #expect(await worktrees.marked(among: [pid], carrying: "DRAKKAR_TEST_MARK", oneOf: ["2"]).isEmpty)
        guard case .linuxStdio = kind else {
            // macOS hides the environment of its own programs, such as `sleep`: none reads as marked.
            _ = try await fixture.disk.run(["kill", "\(pid)"], in: fixture.root)
            return
        }
        #expect(await worktrees.marked(among: [pid], carrying: "DRAKKAR_TEST_MARK", oneOf: ["1"]) == [pid])
        #expect(await worktrees.stop([pid], carrying: "DRAKKAR_TEST_MARK", oneOf: ["1"]).isEmpty)
        #expect(await worktrees.runningProcesses(among: [pid]).isEmpty)
    }

    /// Starts `sleep 120` in `folder` with `DRAKKAR_TEST_MARK=1`, apart from the host's own processes.
    ///
    /// A Linux machine that is this one starts it from the test: Foundation's `Process` on Linux leaves its pipes open
    /// in the children, so a command whose background child outlives it never reads to its end.
    private func leftProcess(in folder: URL, kind: HostKind, disk: any TestDisk) async throws -> Int32 {
        if case .linuxStdio = kind, disk is LocalDisk {
            let child = Process()
            child.executableURL = URL(filePath: "/bin/sleep")
            child.arguments = ["120"]
            child.currentDirectoryURL = folder
            child.environment = ProcessInfo.processInfo.environment.merging(["DRAKKAR_TEST_MARK": "1"]) { $1 }
            try child.run()
            return child.processIdentifier
        }
        let started = try await disk.run(
            ["sh", "-c", "DRAKKAR_TEST_MARK=1 sleep 120 </dev/null >/dev/null 2>&1 & echo $!"],
            in: folder
        )
        return try #require(Int32(started.output.trimming(.whitespacesAndNewlines)))
    }
}
