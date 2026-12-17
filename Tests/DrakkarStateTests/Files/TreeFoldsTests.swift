import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Tree folds")
struct TreeFoldsTests {
    @Test("Folders of a listing: every level once, Changes only above changed files")
    func folders() {
        let tree = FileTree(
            files: ["src/app/a.py", "src/b.py", "docs/x/y/z.md", "top.py"],
            marks: ["src/app/a.py": .modified, "top.py": .untracked]
        )
        #expect(tree.folders(filter: .project) == ["src", "src/app", "docs", "docs/x", "docs/x/y"])
        #expect(tree.folders(filter: .changes) == ["src", "src/app"])
    }

    @Test("Changes opens only the folders in expanded, like Project")
    func changesCollapsed() {
        let tree = FileTree(
            files: ["src/app/a.py", "src/b.py"],
            marks: ["src/app/a.py": .modified, "src/b.py": .added]
        )
        let closed = tree.rows(filter: .changes, expanded: [], showsExcluded: true)
        #expect(closed.map(\.id) == ["src/"])
        #expect(closed.first?.isExpanded == false)
        #expect(tree.rows(filter: .changes, expanded: ["src"], showsExcluded: true).count == 3)
    }

    @Test("The shown rows decide what Expand all and Collapse all can do")
    func foldsOfNodes() {
        let closed = TreeNode(depth: 0, isFolder: true, isExpanded: false)
        let open = TreeNode(depth: 0, isFolder: true, isExpanded: true)
        let file = TreeNode(depth: 1, isFolder: false, isExpanded: false)
        #expect(TreeFolds([closed]) == TreeFolds(canExpand: true, canCollapse: false))
        #expect(TreeFolds([open, file]) == TreeFolds(canExpand: false, canCollapse: true))
        #expect(TreeFolds([file]) == TreeFolds(canExpand: false, canCollapse: false))
    }

    @Test("CHANGED FILES folders are the rows' keys, a compacted chain by its last folder")
    func reviewFolders() {
        let files = ["app/Domains/Billing/a.php", "app/Domains/b.php", "tests/c.php", "d.php"].map {
            ReviewFile(path: $0, oldPath: nil, kind: .modified, additions: 1, deletions: 0)
        }
        #expect(ReviewTree.folders(files) == ["app/Domains", "app/Domains/Billing", "tests"])
        let collapsed = ReviewTree.rows(files, collapsed: ReviewTree.folders(files))
        #expect(collapsed.map(\.path) == ["app/Domains", "tests", "d.php"])
    }
}

@MainActor
@Suite("Files tree buttons")
struct FilesTreeButtonsTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private func makeStore(_ listing: FilesStore.Listing) async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        let copy = project.main.path
        for path in listing.files + [".venv/pyvenv.cfg"] { files.put(copy.appending(path: path), "x\n") }
        var listing = listing
        listing.isLoaded = true
        store.treeListings.listings[copy] = listing
        await store.treeListings.readFolders([""], in: copy)
        return (store, project)
    }

    private static let listing: FilesStore.Listing = {
        var listing = FilesStore.Listing()
        listing.files = ["src/app/a.py", "src/b.py", "node_modules/pkg/index.js", "top.py"]
        listing.ignored = [".venv/"]
        listing.marks = ["src/app/a.py": .modified, ".venv/": .ignored]
        return listing
    }()

    @Test("Expand all in Project opens every listed folder but excluded ones; Collapse all closes all")
    func expandAndCollapseAll() async {
        let (store, project) = await makeStore(Self.listing)
        store.toggleExcludedShown()
        store.expandAll()
        #expect(store.expanded[project.main.path] == ["src", "src/app"])
        #expect(await eventually { store.rows.contains { $0.id == "src/app/a.py" } })
        let rows = store.rows
        #expect(rows.first { $0.id == ".venv/" }?.isExpanded == false)
        #expect(rows.first { $0.id == "node_modules/" }?.isExpanded == false)
        #expect(store.folds(of: rows) == TreeFolds(canExpand: false, canCollapse: true))
        store.collapseAll()
        #expect(store.expanded[project.main.path] == nil)
        #expect(store.folds(of: store.rows) == TreeFolds(canExpand: true, canCollapse: false))
    }

    @Test("Expand all keeps an excluded folder opened by hand open")
    func expandAllKeepsHandOpened() async {
        let (store, project) = await makeStore(Self.listing)
        let venv = FileTreeRow(id: ".venv/", name: ".venv", depth: 0, isFolder: true, isExpanded: false, mark: .ignored)
        store.toggle(venv)
        store.expandAll()
        #expect(store.expanded[project.main.path] == [".venv", "src", "src/app"])
    }

    @Test("Expand all opens an ignored folder with its subfolders, never an excluded one, and then goes off")
    func expandAllIgnored() async {
        var listing = FilesStore.Listing()
        listing.files = ["src/a.py"]
        listing.ignored = [".claude/", "node_modules/"]
        listing.isListed = true
        let (store, project) = await makeStore(listing)
        let copy = project.main.path
        let ignored = [".claude/skills/feature/SKILL.md", ".claude/settings.json", "node_modules/pkg/index.js"]
        for path in ignored { files.put(copy.appending(path: path), "x\n") }
        files.ignoredList.withLock { $0 = ignored }
        await store.treeListings.readFolders([""], in: copy)
        store.toggleExcludedShown()
        #expect(store.rows.first { $0.id == ".claude/" }?.opensWithExpandAll == true)
        store.expandAll()
        #expect(await eventually { store.rows.contains { $0.id == ".claude/skills/feature/SKILL.md" } })
        #expect(store.expanded[copy] == ["src", ".claude", ".claude/skills", ".claude/skills/feature"])
        #expect(store.rows.first { $0.id == "node_modules/" }?.isExpanded == false)
        #expect(store.folds(of: store.rows) == TreeFolds(canExpand: false, canCollapse: true))
    }

    @Test("Changes folds on its own: Collapse all, a click and Expand all leave Project as the reveal left it")
    func changesFolds() async {
        let (store, project) = await makeStore(Self.listing)
        store.filter = .changes
        #expect(store.rows.map(\.id) == ["src/app/"])
        #expect(store.folds(of: store.rows) == TreeFolds(canExpand: true, canCollapse: false))
        store.expandParents(of: "src/app/a.py")
        #expect(store.rows.count == 2)
        store.toggle(store.rows[0])
        #expect(store.rows.count == 1)
        store.expandAll()
        #expect(store.rows.count == 2)
        #expect(store.expanded[project.main.path] == ["src", "src/app"])
    }

    @Test("Select opened file opens the file's folders; in Changes an unchanged file switches to Project")
    func revealActive() async {
        let (store, project) = await makeStore(Self.listing)
        #expect(store.revealActive() == nil)
        files.put(project.main.path.appending(path: "src/b.py"), "b\n")
        store.open("src/b.py", in: project.main.path)
        store.filter = .changes
        store.collapseAll()
        #expect(store.revealActive() == "src/b.py")
        #expect(store.filter == .project)
        #expect(await eventually { store.rows.contains { $0.id == "src/b.py" } })
    }

    @Test("Select opened file on a file in an excluded folder shows the excluded folders again")
    func revealExcluded() async {
        let (store, project) = await makeStore(Self.listing)
        #expect(!store.rows.contains { $0.id == ".venv/" })
        store.open(".venv/pyvenv.cfg", in: project.main.path)
        #expect(store.revealActive() == ".venv/pyvenv.cfg")
        #expect(store.showsExcluded)
        #expect(await eventually { store.rows.contains { $0.id == ".venv/pyvenv.cfg" } })
    }

    @Test("Select opened file keeps Changes for a changed file and opens its folders there")
    func revealChangedInChanges() async {
        let (store, project) = await makeStore(Self.listing)
        files.put(project.main.path.appending(path: "src/app/a.py"), "a\n")
        store.open("src/app/a.py", in: project.main.path)
        store.filter = .changes
        store.collapseAll()
        #expect(store.revealActive() == "src/app/a.py")
        #expect(store.filter == .changes)
        #expect(store.rows.map(\.id) == ["src/app/", "src/app/a.py"])
    }
}
