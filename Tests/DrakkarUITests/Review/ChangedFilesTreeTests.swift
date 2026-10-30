import AppKit
import DrakkarCore
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("CHANGED FILES rows across moves")
struct ChangedFilesTreeTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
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

    /// The row whose VoiceOver label starts with `path`: `src` for a folder, `src/a.swift · modified` for a file.
    private func row(_ path: String, in tree: ChangedFilesTree) throws -> Surface {
        try #require(
            tree.subviews.compactMap { $0 as? Surface }.first {
                $0.accessibilityLabel() == path || $0.accessibilityLabel()?.hasPrefix("\(path) · ") == true
            }
        )
    }

    private func lit(in tree: ChangedFilesTree) -> [String] {
        tree.subviews.compactMap { $0 as? Surface }.filter { $0.background != nil }.compactMap {
            $0.accessibilityLabel()
        }
    }

    /// The `+a −d` of a file row.
    private func counts(_ path: String, in tree: ChangedFilesTree) throws -> TextLabel {
        try #require(
            try row(path, in: tree).subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue.hasPrefix("+") }
        )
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
        let rows = tree.subviews.map(ObjectIdentifier.init)
        tree.keyDown(with: try down())
        #expect(tree.subviews.map(ObjectIdentifier.init) == rows)
        #expect(lit(in: tree) == ["b.swift · modified"])
        #expect(try row("b.swift", in: tree).background == Theme.Color.surfaceSelected)
        // The counts keep their green on the lit row and on the others alike.
        for path in ["a.swift", "b.swift"] {
            let added =
                try counts(path, in: tree).attributedStringValue
                .attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            #expect(added == Theme.Color.statusDone.nsColor)
        }
        tree.keyDown(with: try down())
        #expect(picked == ["b.swift", "c.swift"])
        #expect(lit(in: tree) == ["c.swift · modified"])
        #expect(window.makeFirstResponder(nil))
        #expect(try row("c.swift", in: tree).background == Theme.Color.surfaceSelectedInactive)
    }

    @Test("Another set of files builds the rows again, the selected file still lit")
    func newFilesRebuild() throws {
        let tree = tree([file("a.swift"), file("b.swift")], selected: "b.swift")
        let rows = Set(tree.subviews.map(ObjectIdentifier.init))
        tree.show([file("a.swift"), file("b.swift"), file("c.swift")], selected: "b.swift")
        #expect(tree.subviews.count == 3)
        #expect(rows.isDisjoint(with: tree.subviews.map(ObjectIdentifier.init)))
        #expect(lit(in: tree) == ["b.swift · modified"])
        tree.show([file("a.swift"), file("b.swift", additions: 4), file("c.swift")], selected: "b.swift")
        #expect(try counts("b.swift", in: tree).stringValue == "+4")
    }

    @Test("A closed folder stays closed as the cursor moves and the files change")
    func closedFolderStays() throws {
        let files = [file("src/a.swift"), file("src/b.swift"), file("top.swift")]
        let tree = tree(files, selected: "src/a.swift")
        #expect(tree.takeFocus())
        tree.keyDown(with: try up())
        #expect(lit(in: tree) == ["src"])
        tree.keyDown(with: try left())
        #expect(tree.subviews.count == 2)
        tree.keyDown(with: try down())
        #expect(lit(in: tree) == ["top.swift · modified"])
        #expect(tree.subviews.count == 2)
        tree.show(files + [file("src/c.swift")], selected: "top.swift")
        #expect(tree.subviews.compactMap { $0.accessibilityLabel() } == ["src", "top.swift · modified"])
    }

    @Test("Selecting an untracked file in a closed UNVERSIONED folder opens the folder and lights the file")
    func selectedUntrackedOpens() throws {
        let files = [
            file("a.swift"),
            ReviewFile(path: "new/x.txt", kind: .untracked, additions: 0, deletions: 0),
            ReviewFile(path: "new/y.txt", kind: .untracked, additions: 0, deletions: 0),
        ]
        let tree = ChangedFilesTree(frame: NSRect(x: 0, y: 0, width: 280, height: 0))
        window.contentView?.addSubview(tree)
        tree.show(files, selected: "a.swift", openUnversioned: [""])
        #expect(tree.subviews.count == 3)
        tree.show(files, selected: "new/x.txt", openUnversioned: [""])
        #expect(tree.subviews.count == 5)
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
        let group = try row("Unversioned files", in: tree)
        group.mouseDown(with: try click(1))
        #expect(open)
        #expect(lit(in: tree) == ["a.swift · modified"])
        let reopened = try row("Unversioned files", in: tree)
        reopened.mouseDown(with: try click(1))
        reopened.mouseDown(with: try click(2))
        #expect(!open)
        #expect(lit(in: tree) == ["a.swift · modified"])
    }

    @Test("In a copy of several repositories a click opens only the UNVERSIONED group clicked")
    func unversionedGroupsFoldApart() throws {
        let files = ["api/", "web/"].flatMap { prefix in
            var tracked = file(prefix + "a.swift")
            var untracked = ReviewFile(path: prefix + "x.txt", kind: .untracked, additions: 0, deletions: 0)
            tracked.projectPrefix = prefix
            untracked.projectPrefix = prefix
            return [tracked, untracked]
        }
        let projects = [ReviewTreeProject(name: "api", prefix: "api/"), ReviewTreeProject(name: "web", prefix: "web/")]
        let tree = ChangedFilesTree(frame: NSRect(x: 0, y: 0, width: 280, height: 0))
        window.contentView?.addSubview(tree)
        var open: Set<String> = []
        tree.onUnversionedFold = { group, isOpen in
            if isOpen { open.insert(group) } else { open.remove(group) }
            tree.show(files, projects: projects, selected: "api/a.swift", openUnversioned: open)
        }
        tree.show(files, projects: projects, selected: "api/a.swift")
        let groups = tree.subviews.compactMap { $0 as? Surface }.filter {
            $0.accessibilityLabel()?.hasPrefix("Unversioned files") == true
        }
        try #require(groups.count == 2)
        groups[1].mouseDown(with: try click(1))
        #expect(open == ["web/"])
        let labels = tree.subviews.compactMap { ($0 as? Surface)?.accessibilityLabel() }
        #expect(labels.contains { $0.hasPrefix("web/x.txt") })
        #expect(!labels.contains { $0.hasPrefix("api/x.txt") })
    }

    private func click(_ count: Int) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 200, y: 5),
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
