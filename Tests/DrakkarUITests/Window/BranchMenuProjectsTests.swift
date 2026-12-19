import AppKit
import DrakkarCore
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Branch menu of a folder of several repositories")
struct BranchMenuProjectsTests {
    /// The items of `entries`, dividers and headers left out.
    private static func items(_ entries: [MenuEntry]) -> [MenuItem] {
        entries.compactMap { entry in
            guard case .item(let item) = entry else { return nil }
            return item
        }
    }

    @Test("Actions on all projects come first, then each project with its branch; its submenu acts on it alone")
    func rows() async throws {
        let folder = try BenchProject(name: "ivroshe")
        defer { folder.remove() }
        for name in ["api", "web"] {
            try await folder.run(["init", "-q", "-b", "main", name])
            try await folder.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
        }
        let root = folder.store
        await root.refreshRepository()
        defer { root.members.forEach { $0.close() } }
        let repositories = root.rootRepositories
        #expect(repositories.map(\.project.name) == ["api", "web"])
        let hooks = WindowHooks()

        let entries = BranchMenu.rootEntries(for: root, projects: repositories.map { ($0, []) }, hooks: hooks)

        let rows = Self.items(entries)
        #expect(
            rows.map(\.title) == [
                "Update all projects", "Commit…", "Push…", "New branch in all projects…", "Projects", "api", "web",
            ]
        )
        #expect(rows.map(\.key) == ["⌥⌘T", "⌘K", "⇧⌘K", "⌥⌘N", nil, nil, nil])
        // One commit across the projects: nothing is changed, so no project is named.
        #expect(rows[1].isEnabled)
        #expect(rows[1].detail == nil)
        // Nothing is ahead of an upstream: Push… has no project to push.
        #expect(rows[2].isEnabled == false)
        #expect(rows[2].note == "up to date")
        #expect(rows[4].note == "2")
        #expect(rows[5].note == "main")
        #expect(rows[5].submenu != nil)

        let api = try #require(repositories.first?.store)
        let own = Self.items(BranchMenu.entries(for: api, refs: [], hooks: hooks, asProject: true))
        #expect(
            own.prefix(5).map(\.title) == [
                "Update api", "Commit…", "Push…", "New branch…", "Checkout tag or revision…",
            ]
        )
        #expect(own.allSatisfy { $0.key == nil })
        #expect(own[1].isEnabled == false)
        #expect(own[1].note == "nothing to commit")
        // A branch without an upstream may still go out.
        #expect(own[2].isEnabled)
    }

    @Test("The title bar's branch button opens the menu of a folder of several repositories shown on a server")
    func titleBarOpensThePlacesMenu() async throws {
        let mac = try BenchProject(name: "ivroshe")
        defer { mac.remove() }
        let server = try BenchProject(name: "ivroshe")
        defer { server.remove() }
        for name in ["api", "web"] {
            try await server.run(["init", "-q", "-b", "main", name])
            try await server.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
        }
        let place = server.store
        await place.refreshRepository()
        defer { place.members.forEach { $0.close() } }
        #expect(place.repository.isMultiRepo)
        let app = AppStore(
            services: mac.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        mac.store.app = app
        let model = WindowModel()
        model.projects = [mac.store]
        app.windows = [model]
        // The project's tab shows the server's place: the branch button follows it.
        mac.store.places.shown = place
        let titleBar = TitleBarView(window: model, store: app, hooks: WindowHooks())
        let size = NSSize(width: 900, height: 600)
        let content = FlippedView(frame: NSRect(origin: .zero, size: size))
        let window = Bench.window(with: content, size: size)
        defer { window.close() }
        titleBar.frame = NSRect(x: 0, y: 0, width: size.width, height: DesignTokens.Size.titlebar + 1)
        content.addSubview(titleBar)
        await Bench.drain()
        let branch = try #require(
            titleBar.subviews.first { $0.accessibilityIdentifier() == TitleBarView.branchIdentifier } as? ChromeButton
        )
        let host = try #require(OverlayHost.of(window))

        #expect(branch.accessibilityPerformPress())

        #expect(await eventually { host.subviews.contains { $0 is PopupMenu } })
        let menu = try #require(host.subviews.compactMap { $0 as? PopupMenu }.first)
        func titles(in view: NSView) -> [String] {
            ((view as? MenuRowView).map { [$0.item.title] } ?? []) + view.subviews.flatMap(titles)
        }
        #expect(titles(in: menu).contains("Update all projects"))
        menu.close()
    }

    @Test("A Checkout in a project leaves the open Projects menu: its row and submenu name the new branch")
    func openMenuFollowsCheckout() async throws {
        let folder = try BenchProject(name: "shop")
        defer { folder.remove() }
        for name in ["api", "web"] {
            try await folder.run(["init", "-q", "-b", "main", name])
            try await folder.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
            try await folder.run(["-C", name, "switch", "-q", "-c", "feature/x"])
        }
        let root = folder.store
        await root.refreshRepository()
        defer { root.members.forEach { $0.close() } }
        let app = AppStore(
            services: folder.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        root.app = app
        let model = WindowModel()
        model.projects = [root]
        app.windows = [model]
        let titleBar = TitleBarView(window: model, store: app, hooks: WindowHooks())
        let size = NSSize(width: 900, height: 600)
        let content = FlippedView(frame: NSRect(origin: .zero, size: size))
        let window = Bench.window(with: content, size: size)
        defer { window.close() }
        titleBar.frame = NSRect(x: 0, y: 0, width: size.width, height: DesignTokens.Size.titlebar + 1)
        content.addSubview(titleBar)
        await Bench.drain()
        let branch = try #require(
            titleBar.subviews.first { $0.accessibilityIdentifier() == TitleBarView.branchIdentifier } as? ChromeButton
        )
        let host = try #require(OverlayHost.of(window))
        #expect(branch.accessibilityPerformPress())
        #expect(await eventually { host.subviews.contains { $0 is PopupMenu } })
        let menu = try #require(host.subviews.compactMap { $0 as? PopupMenu }.first)
        func rows(in view: NSView) -> [MenuRowView] {
            view.subviews.flatMap { ($0 as? MenuRowView).map { [$0] } ?? rows(in: $0) }
        }
        func api() -> MenuItem? { rows(in: menu).first { $0.item.title == "api" }?.item }
        #expect(api()?.note == "feature/x")
        let store = try #require(root.rootRepositories.first { $0.project.name == "api" }?.store)
        let main = try #require(await store.gitState.branchRefs().first { $0.kind == .local && $0.name == "main" })

        _ = try await CheckoutStore.checkout(main, in: store, details: folder.git)

        #expect(await eventually { api()?.note == "main" })
        func current() -> [String] {
            guard let submenu = api()?.submenu?() else { return [] }
            return rows(in: submenu).filter { $0.item.star?.isCurrent == true }.map(\.item.title)
        }
        #expect(await eventually { current() == ["main"] })
        menu.close()
    }

    @Test("A second click on the branch button while its menu loads opens no second one: the button stays lit")
    func secondClickWhileLoading() async throws {
        let folder = try BenchProject(name: "shop")
        defer { folder.remove() }
        try await folder.run(["init", "-q", "-b", "main"])
        try await folder.run(["commit", "-q", "--allow-empty", "-m", "initial"])
        await folder.store.refreshRepository()
        let app = AppStore(
            services: folder.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        folder.store.app = app
        let model = WindowModel()
        model.projects = [folder.store]
        app.windows = [model]
        let titleBar = TitleBarView(window: model, store: app, hooks: WindowHooks())
        let size = NSSize(width: 900, height: 600)
        let content = FlippedView(frame: NSRect(origin: .zero, size: size))
        let window = Bench.window(with: content, size: size)
        defer { window.close() }
        titleBar.frame = NSRect(x: 0, y: 0, width: size.width, height: DesignTokens.Size.titlebar + 1)
        content.addSubview(titleBar)
        await Bench.drain()
        let branch = try #require(
            titleBar.subviews.first { $0.accessibilityIdentifier() == TitleBarView.branchIdentifier } as? ChromeButton
        )
        let host = try #require(OverlayHost.of(window))

        #expect(branch.accessibilityPerformPress())
        _ = branch.accessibilityPerformPress()

        #expect(await eventually { host.subviews.contains { $0 is PopupMenu } })
        await Bench.drain()
        let menus = host.subviews.compactMap { $0 as? PopupMenu }
        #expect(menus.count == 1)
        #expect(branch.isOn)
        menus.forEach { $0.close() }
        #expect(!branch.isOn)
    }
}
