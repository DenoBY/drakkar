import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("CHANGED FILES rows across moves")
struct ChangedFilesTreeTests {
    private let window: NSWindow = {
        let window = OffscreenWindow(size: NSSize(width: 280, height: 600))
        return window
    }()

    private func file(_ path: String, additions: Int = 1) -> ReviewFile {
        ReviewFile(path: path, kind: .modified, additions: additions, deletions: 0)
    }

    /// A tree in the window that, as Review does, shows back the file it selected.
    private func tree(_ files: [ReviewFile], selected: String?) -> ChangedFilesTree {
        let tree = ChangedFilesTree(frame: NSRect(x: 0, y: 0, width: 280, height: 0))
        window.contentView?.addSubview(tree)
        tree.onSelect = { [weak tree] path in tree?.show(files, selected: path) }
        tree.show(files, selected: selected)
        return tree
    }

    private func down() throws -> NSEvent { try key(125, NSDownArrowFunctionKey) }
    private func up() throws -> NSEvent { try key(126, NSUpArrowFunctionKey) }
    private func left() throws -> NSEvent { try key(123, NSLeftArrowFunctionKey) }

    private func key(_ code: UInt16, _ character: Int) throws -> NSEvent {
        let text = String(Character(try #require(Unicode.Scalar(character))))
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: text,
                charactersIgnoringModifiers: text,
                isARepeat: false,
                keyCode: code
            )
        )
    }

    /// The rows as VoiceOver reads them, top to bottom.
    private func rows(of tree: ChangedFilesTree) -> [NSAccessibilityElement] {
        (tree.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
    }

    private func labels(of tree: ChangedFilesTree) -> [String] {
        rows(of: tree).compactMap { $0.accessibilityLabel() }
    }

    /// The row whose VoiceOver label starts with `path`: `src` for a folder, `src/a.swift · modified` for a file.
    private func row(_ path: String, in tree: ChangedFilesTree) throws -> NSAccessibilityElement {
        try #require(
            rows(of: tree).first {
                $0.accessibilityLabel() == path || $0.accessibilityLabel()?.hasPrefix("\(path) · ") == true
            }
        )
    }

    /// The rows VoiceOver reads as selected: the lit one.
    private func lit(in tree: ChangedFilesTree) -> [String] {
        rows(of: tree).filter { $0.isAccessibilitySelected() }.compactMap { $0.accessibilityLabel() }
    }

    /// The `+a −d` drawn on a file row.
    private func counts(_ path: String, in tree: ChangedFilesTree) throws -> NSAttributedString {
        try #require(tree.drawnCounts(of: path))
    }

    @Test("↓ lights the next file on the rows already there, and the cursor moves on from it")
    func downLightsInPlace() throws {
        let files = [file("a.swift"), file("b.swift"), file("c.swift")]
        let tree = tree(files, selected: "a.swift")
        var picked: [String] = []
        let select = tree.onSelect
        tree.onSelect = { path in
            picked.append(path)
            select?(path)
        }
        #expect(tree.takeFocus())
        let rows = rows(of: tree).map(ObjectIdentifier.init)
        tree.keyDown(with: try down())
        #expect(self.rows(of: tree).map(ObjectIdentifier.init) == rows)
        #expect(lit(in: tree) == ["b.swift · modified"])
        #expect(tree.fill(ofRow: "b.swift") == Theme.Color.surfaceSelected)
        #expect(tree.fill(ofRow: "a.swift") == nil)
        // The counts keep their green on the lit row and on the others alike.
        for path in ["a.swift", "b.swift"] {
            let added = try counts(path, in: tree).attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            #expect(added == Theme.Color.statusDone.nsColor)
        }
        tree.keyDown(with: try down())
        #expect(picked == ["b.swift", "c.swift"])
        #expect(lit(in: tree) == ["c.swift · modified"])
        #expect(window.makeFirstResponder(nil))
        #expect(tree.fill(ofRow: "c.swift") == Theme.Color.surfaceSelectedInactive)
    }

    @Test("Another set of files builds the rows again, the selected file still lit")
    func newFilesRebuild() throws {
        let tree = tree([file("a.swift"), file("b.swift")], selected: "b.swift")
        // Kept, so that a new row is not given the address of a row let go.
        let before = rows(of: tree)
        tree.show([file("a.swift"), file("b.swift"), file("c.swift")], selected: "b.swift")
        #expect(rows(of: tree).count == 3)
        #expect(Set(before.map(ObjectIdentifier.init)).isDisjoint(with: rows(of: tree).map(ObjectIdentifier.init)))
        #expect(lit(in: tree) == ["b.swift · modified"])
        tree.show([file("a.swift"), file("b.swift", additions: 4), file("c.swift")], selected: "b.swift")
        #expect(try counts("b.swift", in: tree).string == "+4")
    }

    @Test("A closed folder stays closed as the cursor moves and the files change")
    func closedFolderStays() throws {
        let files = [file("src/a.swift"), file("src/b.swift"), file("top.swift")]
        let tree = tree(files, selected: "src/a.swift")
        #expect(tree.takeFocus())
        tree.keyDown(with: try up())
        #expect(lit(in: tree) == ["src"])
        tree.keyDown(with: try left())
        #expect(rows(of: tree).count == 2)
        tree.keyDown(with: try down())
        #expect(lit(in: tree) == ["top.swift · modified"])
        #expect(rows(of: tree).count == 2)
        tree.show(files + [file("src/c.swift")], selected: "top.swift")
        #expect(labels(of: tree) == ["src", "top.swift · modified"])
    }

    @Test("UNVERSIONED opens with its folders open; selecting an untracked file lights it")
    func selectedUntrackedOpens() throws {
        let files = [
            file("a.swift"),
            ReviewFile(path: "new/x.txt", kind: .untracked, additions: 0, deletions: 0),
            ReviewFile(path: "new/y.txt", kind: .untracked, additions: 0, deletions: 0),
        ]
        let tree = ChangedFilesTree(frame: NSRect(x: 0, y: 0, width: 280, height: 0))
        window.contentView?.addSubview(tree)
        tree.show(files, selected: "a.swift", openUnversioned: [""])
        #expect(rows(of: tree).count == 5)
        tree.show(files, selected: "new/x.txt", openUnversioned: [""])
        #expect(rows(of: tree).count == 5)
        #expect(lit(in: tree) == ["new/x.txt · not in git"])
    }

    @Test("A click on UNVERSIONED opens or closes it and lights nothing; a double click opens it once")
    func unversionedClickOnlyFolds() throws {
        let files = [file("a.swift"), ReviewFile(path: "x.txt", kind: .untracked, additions: 0, deletions: 0)]
        let tree = ChangedFilesTree(frame: NSRect(x: 0, y: 0, width: 280, height: 0))
        window.contentView?.addSubview(tree)
        var open = false
        tree.onUnversionedFold = { _, isOpen in
            open = isOpen
            tree.show(files, selected: "a.swift", openUnversioned: isOpen ? [""] : [])
        }
        tree.show(files, selected: "a.swift", openUnversioned: [])
        #expect(tree.takeFocus())
        tree.mouseDown(with: try click(1, on: try row("Unversioned files", in: tree), in: tree))
        #expect(open)
        #expect(lit(in: tree) == ["a.swift · modified"])
        let reopened = try row("Unversioned files", in: tree)
        tree.mouseDown(with: try click(1, on: reopened, in: tree))
        tree.mouseDown(with: try click(2, on: reopened, in: tree))
        #expect(!open)
        #expect(lit(in: tree) == ["a.swift · modified"])
    }

    @Test("In a copy of several UNVERSIONED stands 8 lower with its own project rows; Collapse all closes them")
    func unversionedProjects() throws {
        func file(_ prefix: String, _ path: String, untracked: Bool = false) -> ReviewFile {
            var file = ReviewFile(path: prefix + path, kind: .modified, additions: 1, deletions: 0)
            if untracked { file.kind = .untracked }
            file.projectPrefix = prefix
            return file
        }
        let files = [
            file("api/", "a.swift"), file("api/", "x.txt", untracked: true), file("web/", "y.txt", untracked: true),
        ]
        let projects = [ReviewTreeProject(name: "api", prefix: "api/"), ReviewTreeProject(name: "web", prefix: "web/")]
        let tree = ChangedFilesTree(frame: NSRect(x: 0, y: 0, width: 280, height: 0))
        window.contentView?.addSubview(tree)
        var open: Set<String> = []
        tree.onUnversionedFold = { group, isOpen in
            if isOpen { open.insert(group) } else { open.remove(group) }
            tree.show(files, projects: projects, selected: "api/a.swift", openUnversioned: open)
        }
        tree.show(files, projects: projects, selected: "api/a.swift")
        // web has no tracked change: CHANGED FILES heads api alone.
        #expect(labels(of: tree) == ["api", "api/a.swift · modified", "Unversioned files"])
        let file = try row("api/a.swift", in: tree).accessibilityFrameInParentSpace()
        let group = try row("Unversioned files", in: tree)
        #expect(group.accessibilityFrameInParentSpace().minY == file.maxY + ReviewMetrics.fileRowGap + 8)
        #expect(tree.contentHeight == 3 * (ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap) + 8)
        tree.mouseDown(with: try click(1, on: group, in: tree))
        #expect(open == [""])
        #expect(
            labels(of: tree) == [
                "api", "api/a.swift · modified", "Unversioned files", "Unversioned files in api",
                "api/x.txt · not in git", "Unversioned files in web", "web/y.txt · not in git",
            ]
        )
        // Neither a base nor counts: only the name is drawn.
        #expect(tree.drawnTexts()[3].map(\.plain) == ["api"])
        tree.mouseDown(with: try click(2, on: try row("Unversioned files in api", in: tree), in: tree))
        #expect(!labels(of: tree).contains("api/x.txt · not in git"))
        #expect(labels(of: tree).contains("api/a.swift · modified"))
        #expect(labels(of: tree).contains("web/y.txt · not in git"))
        tree.collapseAll()
        #expect(open.isEmpty)
        tree.onUnversionedFold?("", true)
        #expect(
            labels(of: tree) == [
                "api", "Unversioned files", "Unversioned files in api", "Unversioned files in web",
            ]
        )
        // Picking a new file opens its project's row.
        tree.show(files, projects: projects, selected: "web/y.txt", openUnversioned: open)
        #expect(labels(of: tree).last == "web/y.txt · not in git")
    }

    /// A click of `count` at the middle of `row`, right of its texts.
    private func click(_ count: Int, on row: NSAccessibilityElement, in tree: ChangedFilesTree) throws -> NSEvent {
        let frame = row.accessibilityFrameInParentSpace()
        let location = tree.convert(NSPoint(x: 200, y: frame.midY), to: nil)
        return try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: location,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: count,
                pressure: 1
            )
        )
    }
}
