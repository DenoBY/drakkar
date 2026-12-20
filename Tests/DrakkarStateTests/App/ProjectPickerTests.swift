import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

private func folder(_ path: String) -> URL {
    URL(filePath: path, directoryHint: .isDirectory)
}

@MainActor
@Suite("Project picker")
struct ProjectPickerTests {
    /// Two windows — `drakkar`, `backend` and `meridian` in the first, `shop-api` in the second —
    /// and a Welcome list with a `Clients` group.
    private struct Setup {
        let harness = Harness(repository: FakeRepository(isGit: false))
        let welcome: WelcomeStore
        let window: WindowModel
        let other: WindowModel

        init() async throws {
            let store = harness.store
            await store.start(launchDirectory: nil)
            let drakkar = await store.opened(folder("/Users/me/Projects/drakkar"))
            let window = try #require(store.appWindows.window(of: drakkar))
            await store.open(folder("/Users/me/Projects/backend"), in: window)
            await store.open(folder("/Users/me/Projects/meridian"), in: window)
            let shop = await store.opened(folder("/Users/me/Projects/clients/shop-api"), in: window)
            other = try #require(store.appWindows.detach(shop, frame: nil))
            store.appWindows.select(drakkar)
            self.window = window
            store.knownProjects.all = [
                Project(root: folder("/Users/me/ml")),
                Project(root: folder("/Users/me/Projects/clients/shop-web"), group: "Clients"),
                Project(root: folder("/Users/me/Projects/drakkar")),
                Project(root: folder("/Users/me/.config/kitty-config"), group: "Tools"),
                Project(root: folder("/Users/me/Projects/clients/landing"), group: "Clients"),
                Project(root: folder("/Users/me/Projects/clients/shop-api"), group: "Clients"),
            ]
            store.knownProjects.groups = [ProjectGroup(name: "Clients"), ProjectGroup(name: "Tools")]
            welcome = WelcomeStore(app: store, finder: FakeFinder(), home: folder("/Users/me"))
        }
    }

    @Test("Open projects come window by window, this one first; recent ones follow Welcome without them")
    func sections() async throws {
        let setup = try await Setup()
        let list = setup.welcome.pickerList(for: setup.window)
        #expect(list.open.map(\.project.name) == ["drakkar", "backend", "meridian", "shop-api"])
        #expect(list.open.map(\.isCurrent) == [true, false, false, false])
        #expect(list.open.map(\.otherWindow) == [nil, nil, nil, 2])
        #expect(list.open.first?.project.path == "~/Projects/drakkar")
        #expect(list.recent.map(\.project.name) == ["shop-web", "landing", "kitty-config", "ml"])
        #expect(list.recent.map(\.group) == ["Clients", "Clients", "Tools", nil])
        #expect(list.recent.first?.project.initials == "SW")

        let fromOther = setup.welcome.pickerList(for: setup.other)
        #expect(fromOther.open.map(\.project.name) == ["shop-api", "drakkar", "backend", "meridian"])
        #expect(fromOther.open.map(\.otherWindow) == [nil, 1, 1, 1])
        #expect(fromOther.open.first?.isCurrent == true)
    }

    @Test("Search keeps projects whose name or path matches and marks where")
    func search() async throws {
        let setup = try await Setup()
        let list = setup.welcome.pickerList(for: setup.window)

        let byPath = list.filtered(by: "clients")
        #expect(byPath.open.map(\.project.name) == ["shop-api"])
        #expect(byPath.recent.map(\.project.name) == ["shop-web", "landing"])
        #expect(byPath.open.first?.project.pathMatch == 11..<18)
        #expect(byPath.open.first?.project.nameMatch == nil)

        let byName = list.filtered(by: "  KITTY ")
        #expect(byName.open.isEmpty)
        #expect(byName.recent.map(\.project.name) == ["kitty-config"])
        #expect(byName.recent.first?.project.nameMatch == 0..<5)

        #expect(list.filtered(by: "zebra").isEmpty)
        #expect(list.filtered(by: "") == list)
    }

    @Test("A project in this window selects its tab")
    func showOwnTab() async throws {
        let setup = try await Setup()
        let backend = folder("/Users/me/Projects/backend")
        setup.welcome.showOpen(backend)
        #expect(setup.window.selectedProject?.project.root == backend)
        #expect(setup.harness.store.appWindows.windowToFocus == setup.window.id)
    }

    @Test("A project in another window brings that window forward on it")
    func showOtherWindow() async throws {
        let setup = try await Setup()
        let shop = folder("/Users/me/Projects/clients/shop-api")
        setup.welcome.showOpen(shop)
        #expect(setup.harness.store.appWindows.windowToFocus == setup.other.id)
        #expect(setup.other.selectedProject?.project.root == shop)
        #expect(setup.window.projects.count == 3)
        #expect(setup.window.selectedProject?.project.name == "drakkar")
    }

    @Test("A recent project opens as a new tab at the end of this window; a gone folder opens nothing")
    func openRecent() async throws {
        let setup = try await Setup()
        let landing = folder("/Users/me/Projects/clients/landing")
        setup.harness.files.add(landing, .folder)
        #expect(await setup.welcome.openRecent(landing, in: setup.window))
        #expect(setup.window.projects.map(\.project.name) == ["drakkar", "backend", "meridian", "landing"])
        #expect(setup.window.selectedProject?.project.root == landing)
        #expect(
            setup.welcome.pickerList(for: setup.window).recent.map(\.project.name) == [
                "shop-web", "kitty-config", "ml",
            ]
        )

        #expect(await !setup.welcome.openRecent(folder("/Users/me/ml"), in: setup.window))
        #expect(setup.window.projects.count == 4)
    }
}
