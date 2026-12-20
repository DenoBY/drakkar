import Foundation
import Testing

@testable import DrakkarState

@Suite("Pane tree: split at a side, swap")
struct PaneTreeEditTests {
    private let one = UUID()
    private let two = UUID()
    private let three = UUID()

    /// `one` on the left (60 %), `two` over `three` (30 %) on the right.
    private var tree: PaneTree {
        .split(.sideBySide, ratio: 0.6, .pane(one), .split(.stacked, ratio: 0.3, .pane(two), .pane(three)))
    }

    @Test("A pane put on an edge takes that half of the target, 50/50; the other splits keep their ratios")
    func insertAtEdge() {
        let new = UUID()
        let right = PaneTree.split(.stacked, ratio: 0.3, .pane(two), .pane(three))
        #expect(
            tree.inserting(new, at: .left, of: one)
                == .split(.sideBySide, ratio: 0.6, .split(.sideBySide, ratio: 0.5, .pane(new), .pane(one)), right)
        )
        #expect(
            tree.inserting(new, at: .top, of: one)
                == .split(.sideBySide, ratio: 0.6, .split(.stacked, ratio: 0.5, .pane(new), .pane(one)), right)
        )
        let besideThree = PaneTree.split(.sideBySide, ratio: 0.5, .pane(three), .pane(new))
        #expect(
            tree.inserting(new, at: .right, of: three)
                == .split(.sideBySide, ratio: 0.6, .pane(one), .split(.stacked, ratio: 0.3, .pane(two), besideThree))
        )
        #expect(tree.inserting(new, at: .bottom, of: two).leaves == [one, two, new, three])
        #expect(tree.inserting(new, at: .bottom, of: UUID()) == tree)
    }

    @Test("Swapping trades the places of two panes; splits and ratios stay with the places")
    func swap() {
        let swapped = tree.swapping(one, three)
        let right = PaneTree.split(.stacked, ratio: 0.3, .pane(two), .pane(one))
        #expect(swapped == .split(.sideBySide, ratio: 0.6, .pane(three), right))
        #expect(swapped.ratios == tree.ratios)
        #expect(swapped.swapping(one, three) == tree)
        #expect(tree.replacing(two, with: one).leaves == [one, one, three])
    }

    @Test("Same shape compares panes, axes and nesting, not split sizes")
    func sameShape() {
        let resized = tree.withRatios([0.5, 0.5])
        #expect(tree.hasSameShape(as: resized))
        #expect(!tree.hasSameShape(as: tree.swapping(two, three)))
        let stack = PaneTree.split(.stacked, ratio: 0.3, .pane(two), .pane(three))
        #expect(!tree.hasSameShape(as: .split(.stacked, ratio: 0.6, .pane(one), stack)))
        #expect(!tree.hasSameShape(as: .pane(one)))
    }

    @Test("Below puts a pane in the bottom half of the whole tree")
    func addingBelow() {
        let new = UUID()
        #expect(tree.addingBelow(new) == .split(.stacked, ratio: 0.5, tree, .pane(new)))
    }
}

@MainActor
@Suite("Dropping a pane on a pane, swapping panes")
struct PaneSwapTests {
    /// The workspace `fix` with one tab: claude on the left, a shell on the right and one under it.
    private func splitWorkspace() async throws -> (ProjectStore, TabModel) {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        project.tabState.newTab(.shell)
        let workspace = try #require(project.workspaces.first)
        project.tabState.open(workspace)
        let tab = try #require(project.tabState.tab(for: workspace))
        project.tabState.split(.sideBySide, kind: .shell, in: tab)
        project.tabState.split(.stacked, kind: .shell, in: tab)
        return (project, tab)
    }

    /// A workspace tab with two panes side by side: claude on the left, a shell on the right.
    private func twoPanes() async throws -> (ProjectStore, TabModel) {
        let harness = Harness(repository: FakeRepository(workspaces: ["fix"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        project.tabState.open(workspace)
        let tab = try #require(project.tabState.tab(for: workspace))
        project.tabState.split(.sideBySide, kind: .shell, in: tab)
        return (project, tab)
    }

    @Test("Zsh | claude: claude's left edge is where zsh already is; its other edges change the layout")
    func noOpBesideNeighbour() async throws {
        let (project, tab) = try await twoPanes()
        let (claude, zsh) = (tab.orderedPanes[0], tab.orderedPanes[1])
        project.tabState.swap(zsh, with: claude)
        #expect(project.tabState.isNoOp(zsh, to: .pane(claude.id, .left)))
        #expect(project.tabState.isNoOp(claude, to: .pane(zsh.id, .right)))
        #expect(!project.tabState.isNoOp(zsh, to: .pane(claude.id, .right)))
        #expect(!project.tabState.isNoOp(zsh, to: .pane(claude.id, .top)))
        #expect(!project.tabState.isNoOp(zsh, to: .pane(claude.id, .bottom)))
        #expect(project.tabState.canMove(zsh, to: .pane(claude.id, .right)))
    }

    @Test("Claude | (tests / swift): sides inside the stack that keep it are no-ops; claude onto tests' left is not")
    func noOpNested() async throws {
        let (project, tab) = try await splitWorkspace()
        let panes = tab.orderedPanes
        let (claude, tests, swift) = (panes[0], panes[1], panes[2])
        #expect(project.tabState.isNoOp(tests, to: .pane(swift.id, .top)))
        #expect(project.tabState.isNoOp(swift, to: .pane(tests.id, .bottom)))
        #expect(!project.tabState.isNoOp(swift, to: .pane(tests.id, .top)))
        // Claude leaves the stack alone, then splits tests: (claude | tests) over swift.
        #expect(!project.tabState.isNoOp(claude, to: .pane(tests.id, .left)))
        project.tabState.move(claude, to: .pane(tests.id, .left))
        let top = PaneTree.split(.sideBySide, ratio: 0.5, .pane(claude.id), .pane(tests.id))
        #expect(tab.tree == .split(.stacked, ratio: 0.5, top, .pane(swift.id)))
    }

    @Test("Claude | zsh: zsh onto claude's left edge is a swap; the near edge stays a no-op, top and bottom split")
    func swapEdgeBesideNeighbour() async throws {
        let (project, tab) = try await twoPanes()
        let (claude, zsh) = (tab.orderedPanes[0], tab.orderedPanes[1])
        #expect(project.tabState.isSwap(zsh, to: .pane(claude.id, .left)))
        #expect(project.tabState.isSwap(claude, to: .pane(zsh.id, .right)))
        #expect(!project.tabState.isSwap(zsh, to: .pane(claude.id, .right)))
        #expect(project.tabState.isNoOp(zsh, to: .pane(claude.id, .right)))
        for edge in [PaneEdge.top, .bottom] {
            #expect(!project.tabState.isSwap(zsh, to: .pane(claude.id, edge)))
            #expect(!project.tabState.isNoOp(zsh, to: .pane(claude.id, edge)))
        }
    }

    @Test("Claude | (tests / swift): tests onto swift's bottom is a swap inside the stack; other edges are not")
    func swapEdgeNested() async throws {
        let (project, tab) = try await splitWorkspace()
        let panes = tab.orderedPanes
        let (claude, tests, swift) = (panes[0], panes[1], panes[2])
        #expect(project.tabState.isSwap(tests, to: .pane(swift.id, .bottom)))
        #expect(project.tabState.isSwap(swift, to: .pane(tests.id, .top)))
        #expect(!project.tabState.isSwap(tests, to: .pane(swift.id, .top)))
        #expect(!project.tabState.isSwap(tests, to: .pane(swift.id, .left)))
        #expect(!project.tabState.isSwap(claude, to: .pane(tests.id, .left)))
        #expect(!project.tabState.isSwap(claude, to: .pane(tests.id, .right)))
    }

    @Test("A drop on a pane in another tab is never a no-op")
    func noOpOtherTab() async throws {
        let (project, tab) = try await splitWorkspace()
        let panes = tab.orderedPanes
        project.tabState.move(panes[2], to: .newTabAfter(tab.id))
        #expect(!project.tabState.isNoOp(panes[2], to: .pane(panes[1].id, .bottom)))
        #expect(!project.tabState.isNoOp(panes[1], to: .tab(tab.id)))
    }

    @Test("A drop on the left edge of a pane in the same tab splits it there; the pane keeps its process")
    func dropOnEdgeInTab() async throws {
        let (project, tab) = try await splitWorkspace()
        let ids = tab.orderedPanes.map(\.id)
        let (claude, tests, swift) = (ids[0], ids[1], ids[2])
        let pane = try #require(tab.panes[tests])
        let generation = pane.generation
        #expect(project.tabState.canMove(pane, to: .pane(claude, .left)))
        #expect(!project.tabState.canMove(pane, to: .pane(tests, .left)))

        let result = try #require(project.tabState.move(pane, to: .pane(claude, .left)))
        #expect(result === tab)
        let left = PaneTree.split(.sideBySide, ratio: 0.5, .pane(tests), .pane(claude))
        #expect(tab.tree == .split(.sideBySide, ratio: 0.5, left, .pane(swift)))
        #expect(tab.focusedPaneID == tests)
        #expect(pane.generation == generation)
    }

    @Test("A drop on a pane in another tab of the copy moves the pane there; its emptied tab closes")
    func dropOnEdgeInOtherTab() async throws {
        let (project, tab) = try await splitWorkspace()
        let ids = tab.orderedPanes.map(\.id)
        let tests = try #require(tab.panes[ids[1]])
        let alone = try #require(project.tabState.move(tests, to: .newTabAfter(tab.id)))
        #expect(project.tabState.canMove(tests, to: .pane(ids[2], .top)))

        let result = try #require(project.tabState.move(tests, to: .pane(ids[2], .top)))
        #expect(result === tab)
        #expect(tab.orderedPanes.map(\.id) == ids)
        #expect(!project.tabs.contains { $0 === alone })
        #expect(project.activeTabID == tab.id)
        #expect(tab.focusedPaneID == ids[1])
    }

    @Test("Move to tab with ⇧ puts the pane in the bottom half of the tab")
    func moveToTabBottom() async throws {
        let (project, tab) = try await splitWorkspace()
        let pane = try #require(tab.orderedPanes.last)
        project.tabState.move(pane, to: .newTabAfter(tab.id))
        let before = try #require(tab.tree)

        project.tabState.move(pane, to: .tabBottom(tab.id))
        #expect(tab.tree == .split(.stacked, ratio: 0.5, before, .pane(pane.id)))
        #expect(tab.focusedPaneID == pane.id)
    }

    @Test("Two panes of a tab swap places; ratios stay; the moved pane keeps focus")
    func swapInTab() async throws {
        let (project, tab) = try await splitWorkspace()
        project.tabState.setSplitRatios([0.6, 0.3], in: tab)
        let panes = tab.orderedPanes
        let (claude, tests) = (panes[0], panes[1])
        #expect(project.tabState.canSwap(tests, with: claude))
        #expect(!project.tabState.canSwap(tests, with: tests))

        let result = try #require(project.tabState.swap(tests, with: claude))
        #expect(result === tab)
        #expect(tab.orderedPanes.map(\.id) == [tests.id, claude.id, panes[2].id])
        #expect(tab.tree?.ratios == [0.6, 0.3])
        #expect(tab.focusedPaneID == tests.id)
    }

    @Test("Panes of two tabs of the copy swap tabs; panes of other copies do not")
    func swapAcrossTabs() async throws {
        let (project, tab) = try await splitWorkspace()
        let panes = tab.orderedPanes
        let moved = try #require(project.tabState.move(panes[2], to: .newTabAfter(tab.id)))

        let result = try #require(project.tabState.swap(panes[2], with: panes[0]))
        #expect(result === tab)
        #expect(tab.orderedPanes.map(\.id) == [panes[2].id, panes[1].id])
        #expect(moved.orderedPanes.map(\.id) == [panes[0].id])
        #expect(project.tab(of: panes[0]) === moved)
        #expect(tab.focusedPaneID == panes[2].id)
        #expect(project.activeTabID == tab.id)

        let main = try #require(project.mainTabs.first)
        let mainPane = try #require(main.orderedPanes.first)
        #expect(!project.tabState.canSwap(panes[1], with: mainPane))
        #expect(!project.tabState.canMove(panes[1], to: .pane(mainPane.id, .left)))
        #expect(project.tabState.swap(panes[1], with: mainPane) == nil)
    }
}
