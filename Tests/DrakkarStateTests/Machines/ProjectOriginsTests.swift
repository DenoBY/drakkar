import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

/// The projects a server's setup offers for its git key and as its first project: every project of Welcome, open or
/// not, the open ones first.
@MainActor
@Suite(.hangGuard)
struct ProjectOriginsTests {
    private func folder(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    @Test func closedProjectsOfWelcomeAreOfferedAfterTheOpenOnes() async throws {
        let harness = Harness(
            repository: FakeRepository(isGit: false, origins: [
                "drakkar": "git@github.com:me/drakkar.git",
                "shop": "git@gitlab.com:me/shop.git",
                "billing": "ssh://git@git.example.com:2222/me/billing.git",
                "notes": "git@github.com:me/notes.git",
            ])
        )
        let store = harness.store
        await store.start(launchDirectory: nil)
        await store.open(folder("/Users/me/Projects/drakkar"))
        let now = Date()
        store.knownProjects += [
            Project(root: folder("/Users/me/Projects/notes"), lastOpened: now.addingTimeInterval(-300)),
            Project(root: folder("/Users/me/Projects/shop"), lastOpened: now.addingTimeInterval(-60)),
            // No origin, and only on a server: neither is offered.
            Project(root: folder("/Users/me/Projects/scratch"), lastOpened: now.addingTimeInterval(-30)),
            Project(
                root: folder("/srv/billing"),
                lastOpened: now.addingTimeInterval(-10),
                rootHost: HostID(rawValue: "server")
            ),
            Project(root: folder("/Users/me/Projects/billing"), lastOpened: now.addingTimeInterval(-600)),
        ]

        let offered = await store.projectsWithOrigin()
        #expect(offered.map(\.project.name) == ["drakkar", "shop", "notes", "billing"])
        #expect(
            offered.map(\.origin) == [
                "git@github.com:me/drakkar.git", "git@gitlab.com:me/shop.git", "git@github.com:me/notes.git",
                "ssh://git@git.example.com:2222/me/billing.git",
            ]
        )
    }
}
