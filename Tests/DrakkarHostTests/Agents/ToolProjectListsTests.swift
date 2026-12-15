import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// Whether the engine's list of a project places the folder of an agent that calls a workspace tool, or the list is
/// read again first.
@Suite("Where the list of a project places a caller's folder")
struct ToolProjectListsTests {
    private let root = URL(filePath: "/projects/shop", directoryHint: .isDirectory)

    private func project(layout: WorktreeLayout?) -> ToolProject {
        ToolProject(
            root: root,
            name: "shop",
            layout: layout,
            listed: nil,
            main: ToolWorkspace(name: "main", path: root, isMain: true),
            workspaces: [],
            nested: [],
            rootIsRepository: true,
            others: []
        )
    }

    private func folder(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    @Test("A folder inside the main checkout is listed; one where workspaces are made, or outside, is not")
    func insideTheMainCheckout() {
        let inRepository = project(layout: WorktreeLayout(root: nil, repoKey: "shop-1a2b", legacyFolder: ".worktrees"))
        #expect(inRepository.lists(root))
        #expect(inRepository.lists(folder("/projects/shop/src/app")))
        #expect(inRepository.lists(folder("/projects/shop/.worktreesX")))
        #expect(!inRepository.lists(folder("/projects/shop/.worktrees/ws-1")))
        #expect(!inRepository.lists(folder("/projects/elsewhere")))

        let located = project(
            layout: WorktreeLayout(root: folder("/projects/shop/wt"), repoKey: "shop-1a2b", legacyFolder: ".worktrees")
        )
        #expect(located.lists(folder("/projects/shop/src")))
        #expect(located.lists(folder("/projects/shop/wt")))
        #expect(!located.lists(folder("/projects/shop/wt/shop-1a2b/ws-1")))
        #expect(!located.lists(folder("/projects/shop/.worktrees/old")))

        let outside = project(
            layout: WorktreeLayout(root: folder("/home/.drakkar"), repoKey: "shop-1a2b", legacyFolder: ".worktrees")
        )
        #expect(outside.lists(folder("/projects/shop/src")))
    }

    @Test("Without the layout only the main checkout itself is listed")
    func withoutLayout() {
        let unknown = project(layout: nil)
        #expect(unknown.lists(root))
        #expect(!unknown.lists(folder("/projects/shop/src")))
    }
}
