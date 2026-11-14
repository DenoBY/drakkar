import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A project's places on the servers: kept with its Welcome entry, outliving a close and an open.
@MainActor
@Suite(.hangGuard)
struct ProjectPlacesTests {
    @Test
    func aServersPlaceIsKeptWithTheProjectThroughACloseAndAnOpen() async throws {
        let harness = Harness()
        let project = await harness.open()
        let root = project.project.root
        let thisMac = harness.store.services.thisMacId
        let id = harness.store.projectId(ofProjectAt: root)
        #expect(id == ProjectID(firstOpenedAt: root))
        #expect(harness.store.places(ofProjectAt: root) == [ProjectPlace(hostId: thisMac, path: root)])

        let server = ProjectPlace(hostId: HostID(rawValue: "dev-1"), path: URL(filePath: "/home/dev/projects/sundial/"))
        harness.store.addPlace(server, toProjectAt: root)
        // A place on this Mac is the root: it is not kept.
        harness.store.addPlace(ProjectPlace(hostId: thisMac, path: URL(filePath: "/elsewhere/")), toProjectAt: root)
        #expect(harness.store.places(ofProjectAt: root) == [ProjectPlace(hostId: thisMac, path: root), server])
        #expect(harness.store.snapshot().projects.first { $0.root == root }?.places == [server])

        // Another place on the same server stands in for the first.
        let moved = ProjectPlace(hostId: server.hostId, path: URL(filePath: "/srv/sundial/"))
        harness.store.addPlace(moved, toProjectAt: root)
        #expect(harness.store.knownProject(at: root)?.places == [moved])

        harness.store.closeProject(project)
        _ = await harness.store.open(root)
        #expect(harness.store.knownProject(at: root)?.places == [moved])
        #expect(harness.store.projectId(ofProjectAt: root) == id)

        harness.store.removePlace(on: server.hostId, fromProjectAt: root)
        #expect(harness.store.places(ofProjectAt: root) == [ProjectPlace(hostId: thisMac, path: root)])
    }
}
