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
        let id = harness.store.knownProjects.projectId(ofProjectAt: root)
        #expect(id == ProjectID(firstOpenedAt: root))
        #expect(harness.store.knownProjects.places(ofProjectAt: root) == [ProjectPlace(hostId: thisMac, path: root)])

        let server = ProjectPlace(hostId: HostID(rawValue: "dev-1"), path: URL(filePath: "/home/dev/projects/sundial/"))
        harness.store.knownProjects.addPlace(server, toProjectAt: root)
        // A place on this Mac is the root: it is not kept.
        harness.store.knownProjects.addPlace(
            ProjectPlace(hostId: thisMac, path: URL(filePath: "/elsewhere/")),
            toProjectAt: root
        )
        #expect(
            harness.store.knownProjects.places(ofProjectAt: root) == [
                ProjectPlace(hostId: thisMac, path: root), server,
            ]
        )
        #expect(harness.store.stateKeeper.snapshot().projects.first { $0.root == root }?.places == [server])

        // Another place on the same server stands in for the first.
        let moved = ProjectPlace(hostId: server.hostId, path: URL(filePath: "/srv/sundial/"))
        harness.store.knownProjects.addPlace(moved, toProjectAt: root)
        #expect(harness.store.knownProjects.knownProject(at: root)?.places == [moved])

        harness.store.appWindows.closeProject(project)
        _ = await harness.store.open(root)
        #expect(harness.store.knownProjects.knownProject(at: root)?.places == [moved])
        #expect(harness.store.knownProjects.projectId(ofProjectAt: root) == id)

        harness.store.knownProjects.removePlace(on: server.hostId, fromProjectAt: root)
        #expect(harness.store.knownProjects.places(ofProjectAt: root) == [ProjectPlace(hostId: thisMac, path: root)])
    }

    @Test
    func aServerThatTookANewInstallForgetsTheOldInstallsPlacesButARootThere() async throws {
        let harness = Harness()
        let project = await harness.open()
        let root = project.project.root
        let thisMac = harness.store.services.thisMacId
        let old = HostID(rawValue: "old-install")
        let other = ProjectPlace(hostId: HostID(rawValue: "dev-2"), path: URL(filePath: "/srv/sundial/"))
        let gone = ProjectPlace(hostId: old, path: URL(filePath: "/root/projects/sundial/"))
        harness.store.knownProjects.addPlace(gone, toProjectAt: root)
        harness.store.knownProjects.addPlace(other, toProjectAt: root)
        // A project that lives only on that server.
        let onlyThere = URL(filePath: "/root/projects/backend/")
        harness.store.knownProjects.all.append(Project(root: onlyThere, rootHost: old))

        harness.store.knownProjects.forgetPlaces(on: old)

        #expect(
            harness.store.knownProjects.places(ofProjectAt: root) == [ProjectPlace(hostId: thisMac, path: root), other]
        )
        #expect(harness.store.stateKeeper.snapshot().projects.first { $0.root == root }?.places == [other])
        #expect(harness.store.knownProjects.knownProject(at: onlyThere)?.rootHost == old)
    }
}
