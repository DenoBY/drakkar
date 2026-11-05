import DrakkarCore
import Testing

@Suite("File paths read as a tree of folders")
struct FolderTreeTests {
    private let paths = [
        "scripts/remote_collect.py",
        "scripts/collect.py",
        "notes10.txt",
        "data/known.md",
        "data/details-2026-11-04.md",
        "Zebra.md",
        "notes2.txt",
        "PROMPT.md",
        "alpha/one.md",
        "templates/mail/subject.txt",
        "templates/mail/body.md",
        "templates/cover.md",
    ]

    @Test("The main file, the folders, the other files; naturally and without case on each level")
    func order() {
        let tree = FolderTreeNode.tree(of: paths, main: "PROMPT.md")
        #expect(
            tree.map(\.path) == [
                "PROMPT.md", "alpha", "data", "scripts", "templates", "notes2.txt", "notes10.txt", "Zebra.md",
            ]
        )
        #expect(tree.map(\.isFolder) == [false, true, true, true, true, false, false, false])
        let upper = FolderTreeNode.tree(of: ["b.md", "A.md", "c10/x", "C2/x"])
        #expect(upper.map(\.path) == ["C2", "c10", "A.md", "b.md"])
    }

    @Test("A main file goes first only at the root, and only when it is there")
    func mainFile() {
        let tree = FolderTreeNode.tree(of: ["a/SKILL.md", "a/b.md", "c.md", "SKILL.md"], main: "SKILL.md")
        #expect(tree.map(\.path) == ["SKILL.md", "a", "c.md"])
        #expect(tree[1].children.map(\.path) == ["a/b.md", "a/SKILL.md"])
        #expect(FolderTreeNode.tree(of: ["b.md", "a.md"], main: "SKILL.md").map(\.path) == ["a.md", "b.md"])
    }

    @Test("Folders nest, a folder holding its folders before its files; a row is named by the last part of its path")
    func nesting() throws {
        let tree = FolderTreeNode.tree(of: paths, main: "PROMPT.md")
        let templates = try #require(tree.first { $0.path == "templates" })
        #expect(templates.children.map(\.path) == ["templates/mail", "templates/cover.md"])
        #expect(templates.children[0].name == "mail")
        #expect(templates.children[0].children.map(\.name) == ["body.md", "subject.txt"])
        #expect(templates.children[0].children[0].path == "templates/mail/body.md")
    }

    @Test("What lies in a collapsed folder does not show; the depth counts the folders above")
    func rows() {
        let tree = FolderTreeNode.tree(of: ["a/b/c.md", "a/d.md", "e.md"])
        let all = FolderTreeNode.rows(of: tree) { _ in false }
        #expect(all.map(\.node.path) == ["a", "a/b", "a/b/c.md", "a/d.md", "e.md"])
        #expect(all.map(\.depth) == [0, 1, 2, 1, 0])
        let inner = FolderTreeNode.rows(of: tree) { $0 == "a/b" }
        #expect(inner.map(\.node.path) == ["a", "a/b", "a/d.md", "e.md"])
        let outer = FolderTreeNode.rows(of: tree) { $0 == "a" }
        #expect(outer.map(\.node.path) == ["a", "e.md"])
    }

    @Test("A path knows the folders above it, the nearest first, and joins its folder without a slash at the root")
    func foldersAbove() {
        #expect(FolderTreeNode.folders(above: "a/b/c.md") == ["a/b", "a"])
        #expect(FolderTreeNode.folders(above: "c.md").isEmpty)
        #expect(FolderTreeNode.folder(of: "a/b/c.md") == "a/b")
        #expect(FolderTreeNode.folder(of: "c.md").isEmpty)
        #expect(FolderTreeNode.join("a/b", "c.md") == "a/b/c.md")
        #expect(FolderTreeNode.join("", "c.md") == "c.md")
    }

    @Test("A path with nothing in it gives no row")
    func emptyPath() {
        #expect(FolderTreeNode.tree(of: ["", "/"]).isEmpty)
    }
}
