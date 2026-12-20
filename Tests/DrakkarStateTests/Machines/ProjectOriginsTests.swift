import DrakkarModel
import DrakkarTestSupport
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
            repository: FakeRepository(
                isGit: false,
                origins: [
                    "drakkar": "git@github.com:me/drakkar.git",
                    "shop": "git@gitlab.com:me/shop.git",
                    "billing": "ssh://git@git.example.com:2222/me/billing.git",
                    "notes": "git@github.com:me/notes.git",
                ]
            )
        )
        let store = harness.store
        await store.start(launchDirectory: nil)
        await store.open(folder("/Users/me/Projects/drakkar"))
        let now = Date()
        store.knownProjects.all += [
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

        let offered = await store.serverPlaces.projectsWithOrigins()
        #expect(offered.map(\.project.name) == ["drakkar", "shop", "notes", "billing"])
        #expect(
            offered.map(\.origin) == [
                "git@github.com:me/drakkar.git", "git@gitlab.com:me/shop.git", "git@github.com:me/notes.git",
                "ssh://git@git.example.com:2222/me/billing.git",
            ]
        )
        #expect(offered.map(\.origins) == offered.map { $0.origin.map { [$0] } ?? [] })
    }

    @Test func aFolderOfSeveralRepositoriesBringsTheOriginsOfItsRepositories() async throws {
        let disk = FileManager.default.temporaryDirectory.appending(path: "origins-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: disk) }
        // `shop` is open, `gb2b` only on Welcome; neither folder is a repository itself.
        for repository in ["shop/back", "shop/front", "shop/infra", "gb2b/gb2b-back", "gb2b/gb2b-front"] {
            try FileManager.default.createDirectory(
                at: disk.appending(path: "\(repository)/.git"),
                withIntermediateDirectories: true
            )
        }
        let harness = Harness(
            repository: FakeRepository(
                isGit: false,
                origins: [
                    "back": "git@bitbucket.org:team/shop-back.git",
                    "front": "git@bitbucket.org:team/shop-front.git",
                    "infra": "git@gitlab.com:team/infra.git",
                    "gb2b-back": "git@bitbucket.org:team/gb2b-back.git",
                    "gb2b-front": "git@bitbucket.org:team/gb2b-front.git",
                ]
            ),
            root: disk.appending(path: "shop", directoryHint: .isDirectory)
        )
        let store = harness.store
        await store.start(launchDirectory: nil)
        await store.open(harness.root)
        store.knownProjects.all += [Project(root: disk.appending(path: "gb2b", directoryHint: .isDirectory))]

        let offered = await store.serverPlaces.projectsWithOrigins()
        #expect(offered.map(\.project.name) == ["shop", "gb2b"])
        #expect(offered.map(\.origin) == [nil, nil])
        #expect(
            offered.map(\.origins) == [
                [
                    "git@bitbucket.org:team/shop-back.git", "git@bitbucket.org:team/shop-front.git",
                    "git@gitlab.com:team/infra.git",
                ],
                ["git@bitbucket.org:team/gb2b-back.git", "git@bitbucket.org:team/gb2b-front.git"],
            ]
        )
    }
}
