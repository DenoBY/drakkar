import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The projects this Mac's host is told", .hangGuard)
struct ProjectsTellingTests {
    private func told(_ harness: Harness) async -> HostProjectList? {
        try? await HostProjects(client: harness.store.machines.thisMac.client).list()
    }

    @Test("An open project is told by its Welcome name; renamed and closed, it is told again")
    func openRenamedClosed() async throws {
        let folder = try TempFolder()
        let harness = Harness(root: folder.url)
        let project = await harness.open()
        let id = harness.store.knownProjects.projectId(ofProjectAt: project.project.root)
        #expect(await eventually { await told(harness)?.projects.map(\.id) == [id] })
        let whileOpen = try #require(await told(harness)?.projects.first).obstacle
        #expect(whileOpen == nil || whileOpen == .noAgent)

        harness.store.knownProjects.renameKnownProject(project.project.root, to: "Shop")
        #expect(await eventually { await told(harness)?.projects.map(\.name) == ["Shop"] })

        harness.store.appWindows.closeProject(project)
        #expect(await eventually { await told(harness)?.projects.first?.obstacle == .closedOnMac })
    }

    @Test("The agents installed on the Mac are told, and a project that lives only on a server is not")
    func agentsAndServersOwn() async throws {
        let harness = Harness()
        _ = await harness.open()
        let there = Project(
            root: URL(filePath: "/srv/app", directoryHint: .isDirectory),
            rootHost: HostID(rawValue: "server")
        )
        harness.store.knownProjects.all.append(there)
        let installed = harness.store.agentPrograms.installed
        #expect(await eventually { await told(harness)?.agents == installed })
        #expect(await told(harness)?.projects.contains { $0.id == there.projectId } == false)
    }
}
