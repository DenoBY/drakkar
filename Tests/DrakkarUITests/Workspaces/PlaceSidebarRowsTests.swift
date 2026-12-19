import AppKit
import DrakkarModel
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// The Workspaces sidebar of a project on two machines: each place's sidebar lists every place's rows, tabs and
/// agents' copies, in one order, so showing the other place moves no row and opens or closes none.
@MainActor
@Suite("Every place's rows in each place's sidebar")
struct PlaceSidebarRowsTests {
    /// This Mac's store of sundial and the store of its place on a server, each with two tabs on main, a workspace,
    /// and on the server an agent's copy of main; a sidebar of each, sharing the window's open rows.
    private struct Fixture {
        let benches: [BenchProject]
        let groups = CopyGroupStates()
        let macTabs: [TabModel]
        let serverTabs: [TabModel]
        let macSidebar: WorkspacesSidebar
        let serverSidebar: WorkspacesSidebar

        var mac: ProjectStore { benches[0].store }
        var server: ProjectStore { benches[1].store }

        init() throws {
            let macBench = try BenchProject(name: "sundial")
            benches = [macBench, try BenchProject(name: "sundial-server", home: macBench.store)]
            let (mac, server) = (benches[0].store, benches[1].store)
            mac.places.stores = [server]
            macTabs = Self.dress(mac, tabs: ["mac-one", "mac-two"], workspace: "mac-ws")
            serverTabs = Self.dress(server, tabs: ["server-one", "server-two"], workspace: "server-ws")
            let copy = WorkspaceModel(
                path: server.project.root.appending(path: ".claude/worktrees/agent-a19", directoryHint: .isDirectory),
                isMain: false,
                branch: "worktree-agent-a19",
                folderName: "agent-a19",
                kind: .agent(AgentWorktreeOwner(agent: "claude", displayName: "Claude"))
            )
            server.agentWorktrees = [server.main.path: [copy]]
            macSidebar = WorkspacesSidebar(project: mac, hooks: WindowHooks(), copyGroups: groups)
            serverSidebar = WorkspacesSidebar(project: server, hooks: WindowHooks(), copyGroups: groups)
        }

        func remove() { benches.forEach { $0.remove() } }

        /// Gives `store` a repository, a shell tab on main per title in `tabs`, the first in front, and the
        /// workspace `workspace`.
        private static func dress(_ store: ProjectStore, tabs titles: [String], workspace: String) -> [TabModel] {
            store.repository = .git(hasCommits: true)
            let tabs = titles.map { title in
                let tab = TabModel(workspacePath: store.main.path)
                tab.add(PaneModel(kind: .shell, directory: store.main.path), beside: nil, axis: .sideBySide)
                tab.customTitle = title
                return tab
            }
            store.tabs = tabs
            store.activeTabID = tabs.first?.id
            let folder = store.project.root.deletingLastPathComponent().appending(path: workspace)
            store.workspaces = [WorkspaceModel(path: folder, isMain: false, branch: workspace, folderName: workspace)]
            return tabs
        }
    }

    /// One row of a sidebar as it reads: its kind, what it says and where it stands.
    private struct Row: Equatable, CustomStringConvertible {
        let kind: String
        let text: String
        let top: CGFloat
        let height: CGFloat

        var description: String { "\(kind) \(text) @\(top)+\(height)" }
    }

    /// The rows `sidebar` lists, top to bottom, laid out at the sidebar's default width.
    private func rows(of sidebar: WorkspacesSidebar) -> [Row] {
        sidebar.renderObserved()
        sidebar.frame = NSRect(x: 0, y: 0, width: 280, height: 2000)
        sidebar.needsLayout = true
        sidebar.layoutSubtreeIfNeeded()
        return listed(in: sidebar).map { view in
            Row(
                kind: String(describing: type(of: view)),
                text: texts(in: view).joined(separator: " "),
                top: view.frame.minY,
                height: view.frame.height
            )
        }
    }

    /// The rows of workspaces, tabs and copies `sidebar` shows, top to bottom.
    private func listed(in sidebar: WorkspacesSidebar) -> [NSView] {
        let kinds: [NSView.Type] = [WorkspaceRowView.self, TabRowView.self, WorktreeGroupRow.self, AgentCopyRow.self]
        return sidebar.subviews
            .filter { view in !view.isHidden && kinds.contains { type(of: view) == $0 } }
            .sorted { $0.frame.minY < $1.frame.minY }
    }

    /// The visible text of `view`, in subview order.
    private func texts(in view: NSView) -> [String] {
        view.subviews.flatMap { subview -> [String] in
            guard !subview.isHidden else { return [] }
            let own = (subview as? NSTextField).map { [$0.stringValue] } ?? []
            return own.filter { !$0.isEmpty } + texts(in: subview)
        }
    }

    /// The row of the tab named `title` in `sidebar`.
    private func tabRow(_ title: String, in sidebar: WorkspacesSidebar) throws -> TabRowView {
        try #require(
            listed(in: sidebar).compactMap { $0 as? TabRowView }.first { texts(in: $0).contains(title) },
            "the row of \(title)"
        )
    }

    @Test("Both places' tab rows are listed whichever place is shown, each row where it is in the other's sidebar")
    func sameRowsInEveryPlace() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let shownMac = rows(of: fixture.macSidebar)
        let shownServer = rows(of: fixture.serverSidebar)

        #expect(shownMac == shownServer)
        let tabs = shownMac.filter { $0.kind == "TabRowView" }.map(\.text)
        #expect(tabs.count == 4)
        for title in ["mac-one", "mac-two", "server-one", "server-two"] {
            #expect(tabs.contains { $0.contains(title) }, "\(title) listed")
        }
        // This Mac's main, its tabs, then the server's main and its copies and tabs; the workspaces in the same order.
        let order = shownMac.map(\.text).filter { $0.contains("-one") || $0.contains("-two") || $0.contains("-ws") }
        #expect(
            order.map { $0.components(separatedBy: " ").first { $0.contains("-") } ?? "" }
                == ["mac-one", "mac-two", "server-one", "server-two", "mac-ws", "server-ws"]
        )
        #expect(shownMac.contains { $0.kind == "WorktreeGroupRow" })
    }

    @Test("Only the tab in front of the place shown is lit; the other place's are listed unlit")
    func onlyTheShownPlaceIsLit() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = rows(of: fixture.macSidebar)
        _ = rows(of: fixture.serverSidebar)
        let selected = Theme.Color.surfaceSelected

        #expect(try tabRow("mac-one", in: fixture.macSidebar).background == selected)
        #expect(try tabRow("server-one", in: fixture.macSidebar).background == nil)
        #expect(try tabRow("server-one", in: fixture.serverSidebar).background == selected)
        #expect(try tabRow("mac-one", in: fixture.serverSidebar).background == nil)
    }

    @Test("A click on another place's tab row shows that place with the tab in front, this Mac's tab left as it was")
    func clickShowsThePlace() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = rows(of: fixture.macSidebar)

        try tabRow("server-two", in: fixture.macSidebar).onOpen?()

        #expect(fixture.mac.shownStore === fixture.server)
        #expect(fixture.server.activeTab === fixture.serverTabs[1])
        #expect(fixture.mac.activeTab === fixture.macTabs[0])
    }

    @Test("A group of another place's copies opened in one sidebar is open in the other place's too")
    func openGroupsFollow() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = rows(of: fixture.serverSidebar)
        _ = rows(of: fixture.macSidebar)
        let group = try #require(listed(in: fixture.macSidebar).compactMap { $0 as? WorktreeGroupRow }.first)

        group.onToggle?()

        let shownMac = rows(of: fixture.macSidebar)
        #expect(shownMac.contains { $0.kind == "AgentCopyRow" })
        #expect(rows(of: fixture.serverSidebar) == shownMac)
    }
}
