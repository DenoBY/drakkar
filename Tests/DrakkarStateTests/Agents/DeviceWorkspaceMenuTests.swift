import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@Suite("The menu of a workspace on a device, on real repositories", .serialized, .hangGuard)
@MainActor
struct DeviceWorkspaceMenuTests {
    private struct Stand {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let workspace: WorkspaceModel
        let phone: HostClient
        let address: WorkspaceAddress

        var projects: HostProjects { HostProjects(client: phone) }
        var tabs: [TabModel] { project.tabs(for: workspace) }

        @MainActor
        init() async throws {
            disk = try await DiskWorkspaces(hostPreferences: true)
            await disk.app.start(launchDirectory: nil)
            project = await disk.open(disk.repo())
            workspace = try await disk.newWorkspace(in: project)
            let engine = try #require(disk.played.engine.withLock { $0 })
            phone = HostClient(
                identity: HostClient.Identity(
                    build: engine.identity.build,
                    client: ClientInfo(kind: .ios, id: "phone", name: "iPhone"),
                    requiresExactBuild: false
                )
            )
            let peer = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))
            _ = try await phone.connect(over: await engine.connectInMemory(as: peer))
            let projects = HostProjects(client: phone)
            let root = PathKey.normalized(disk.repo())
            let found = await eventuallyRead {
                try? await projects.list().projects.first { PathKey.normalized($0.path) == root }
            }
            let id = try #require(found).id
            let folder = PathKey.normalized(workspace.path)
            let listed = try await projects.workspaces(of: id).first { PathKey.normalized($0.folder) == folder }
            address = .workspace(project: id, id: try #require(listed?.id))
            #expect(await eventually { await engine.windowClient != nil })
        }

        func facts() async throws -> WorkspaceDeleteFacts {
            switch try await projects.deleteFacts(of: address) {
            case .facts(let facts): return facts
            case .refused(let reason):
                Issue.record("\(reason)")
                throw CancellationError()
            }
        }
    }

    @Test("A workspace deleted on a device goes with its tabs, and comes back with them")
    func deletedAndBroughtBack() async throws {
        let stand = try await Stand()
        let workspace = stand.workspace
        let agent = try #require(stand.tabs.first?.orderedPanes.first).agentID
        stand.disk.app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "ws", agentID: agent))
        try stand.disk.write("draft.txt", "draft\n", in: workspace.path)

        let shown = try await stand.facts()
        #expect(shown.name == workspace.name && shown.losesWork && shown.obstacle == nil)
        let agreed = WorkspaceDeleteAgreement(key: shown.key, losesWork: true)
        let answer = try await stand.projects.delete(stand.address, agreed: agreed)
        guard case .deleted(let gone) = answer else {
            Issue.record("\(answer)")
            return
        }
        #expect(!stand.disk.exists(workspace.path) && stand.tabs.isEmpty)
        #expect(await eventually { stand.project.workspace(spelledAnyWay: workspace.path) == nil })
        #expect(await eventually { stand.disk.app.trash.keeps(gone.id) })

        #expect(try await stand.projects.undoDelete(gone.id) == .restored)
        #expect(stand.disk.exists(workspace.path.appending(path: "draft.txt")))
        #expect(await eventually { stand.project.workspace(spelledAnyWay: workspace.path) != nil })
        #expect(await eventually { stand.project.tabs.contains { $0.agentPane?.agentID == agent } })
        #expect(await eventually { !stand.disk.app.trash.keeps(gone.id) })
    }

    @Test("What the window does with the workspace keeps it, and the device is told why")
    func theWindowKeepsIt() async throws {
        let stand = try await Stand()
        let removals = stand.project.removals
        removals.finishingByUser.insert(PathKey.normalized(stand.workspace.path))
        let shown = try await stand.facts()
        #expect(shown.obstacle == WorkspaceHold.beingFinished.sentence(of: stand.workspace.name))
        let answer = try await stand.projects.delete(stand.address, agreed: .init(key: shown.key))
        #expect(answer == .kept(WorkspaceHold.beingFinished.sentence(of: stand.workspace.name)))
        #expect(stand.disk.exists(stand.workspace.path))
    }

    @Test("A name given on a device shows in the window's row, and goes back to the folder's")
    func renamed() async throws {
        let stand = try await Stand()
        let own = stand.workspace.name
        try await stand.projects.rename(stand.address, to: "Login form")
        #expect(await eventually { stand.workspace.displayName == "Login form" })
        try await stand.projects.rename(stand.address, to: stand.workspace.folderName)
        #expect(await eventually { stand.workspace.displayName == nil && stand.workspace.name == own })
    }
}
