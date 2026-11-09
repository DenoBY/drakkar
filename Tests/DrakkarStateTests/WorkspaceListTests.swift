import DrakkarModel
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

    /// Looks every 20 ms, up to 10 s, until `condition` holds.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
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

    @Test("A workspace the app makes shows from its start and never drops out while the host tells of it")
    func ownCreation() async throws {
        let disk = try await DiskWorkspaces(gitThroughHost: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let before = Set(project.workspaces.map(\.path))
        let creation = Task { try await disk.newWorkspace(in: project) }
        var seen: URL?
        var dropped = false
        // Watches through the creation and the host's events after it: once shown, the row stays.
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            let new = project.workspaces.first { !before.contains($0.path) }?.path
            if let seen, new != seen { dropped = true }
            if seen == nil { seen = new }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let made = try await creation.value
        #expect(seen == made.path)
        #expect(!dropped)
        #expect(project.workspaces.count == before.count + 1)
    }
}
