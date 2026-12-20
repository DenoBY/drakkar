import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A project's workspaces as this Mac's host lists them: what comes or goes past the app shows, and what the app
/// makes itself never drops out on the way.
@Suite("A project's workspaces from the host's list", .hangGuard)
@MainActor
struct WorkspaceListTests {
    /// Whether the project shows a copy at `folder`.
    private func shows(_ folder: URL, in project: ProjectStore) -> Bool {
        project.copies.contains { PathKey.normalized($0.path) == PathKey.normalized(folder) }
    }

    @Test("A worktree added or removed in a terminal comes and goes: the host tells, the app watches nothing of it")
    func pastTheApp() async throws {
        // The app's own folder watching is a fake that tells nothing: only the host can.
        let disk = try await DiskWorkspaces(gitThroughHost: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let folder = disk.base.appending(path: "by-hand", directoryHint: .isDirectory)
        #expect(!shows(folder, in: project))

        _ = try await disk.git("worktree", "add", "-b", "by-hand", folder.path(percentEncoded: false), in: disk.repo())
        #expect(await eventually { shows(folder, in: project) })

        _ = try await disk.git("worktree", "remove", folder.path(percentEncoded: false), in: disk.repo())
        #expect(await eventually { !shows(folder, in: project) })
    }

    @Test("A project opened as the app starts reads its list once the host's word on workspaces is followed")
    func listAfterFollowing() async throws {
        // A workspace made between a list read before the following and its start would be told to no one.
        let held = HeldListFollowing()
        let disk = try await DiskWorkspaces(gitThroughHost: true, transport: held.wrap)
        await disk.app.start(launchDirectory: disk.repo())
        #expect(await eventually { held.listed })
        #expect(!held.listedWhileHeld)
    }

    @Test("The windows open when this Mac's host does not answer the handshake: they do not wait for the following")
    func hostOutOfReach() async throws {
        let harness = Harness()
        _ = await harness.open()
        // Quits as the app does: a save of this run still under way would land after the state the relaunch reads.
        await harness.store.shutdown()
        #expect(harness.appState.saved.withLock { $0 }?.windows.isEmpty == false)
        let outOfReach = LocalHost(hostId: HostID(rawValue: UUID().uuidString), build: "test") {
            let (client, host) = InMemoryTransport.pair()
            host.close()
            return client
        }
        let relaunched = AppStore(
            services: harness.store.services,
            thisMac: outOfReach,
            commandShortcut: { _, _ in nil }
        )
        await relaunched.start(launchDirectory: nil)
        #expect(!relaunched.appWindows.windows.isEmpty)
        await relaunched.shutdown()
    }

    @Test("A workspace the app makes shows from its start and never drops out while the host tells of it")
    func ownCreation() async throws {
        let disk = try await DiskWorkspaces(gitThroughHost: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let before = Set(project.workspaces.map(\.path))
        var deliveries = await disk.app.machines.thisMac.client.events([.workspaces]).makeAsyncIterator()
        guard case .snapshot = try await deliveries.next() else {
            Issue.record("No snapshot first")
            return
        }
        // Watches through the creation, the host's word of it and the app's reading after it: once shown, the row
        // stays.
        let watch = Task { @MainActor in
            var seen: URL?
            var dropped = false
            while !Task.isCancelled {
                let new = project.workspaces.first { !before.contains($0.path) }?.path
                if let seen, new != seen { dropped = true }
                if seen == nil { seen = new }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return (seen, dropped)
        }
        let made = try await disk.newWorkspace(in: project)
        while let delivery = try await deliveries.next() {
            guard case .event(let event) = delivery, case .workspaceListed(.created, let told) = event.body,
                PathKey.normalized(told.workspace) == PathKey.normalized(made.path)
            else { continue }
            break
        }
        await project.refreshGit()
        watch.cancel()
        let (seen, dropped) = await watch.value
        #expect(seen == made.path)
        #expect(!dropped)
        #expect(project.workspaces.count == before.count + 1)
    }
}
