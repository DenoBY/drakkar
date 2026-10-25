import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The Files mode: the tree is the folder on disk with ignored entries hidden until the eye shows them and
/// no empty folders; a file opened from the tree, edited and
/// saved with ⌘S; ⌘P opens a file by part of its name; ⇧⌘F finds a line, a click picks the match and
/// Return opens the file on that line; a click on an empty spot of either panel keeps it open; code nested
/// in code — a template string in JSX — is coloured by what it is; ⌘P in a project without files says what
/// to type.
enum FilesEditorScenario {
    static let notes = "notes.txt"
    static let cart = "src/cart.py"
    static let checkout = "src/checkout.py"
    static let notesText = "first line\n"
    static let typed = "hello "
    static let files: [String: String] = [
        ".gitignore": ".env\nbuild/\n",
        notes: notesText,
        cart: "from src.checkout import SHIPPING_FEE\n\n\ndef total(items):\n    return sum(items) + SHIPPING_FEE\n",
        checkout: "\"\"\"Checkout.\"\"\"\n\nSHIPPING_FEE = 5\n",
        banner: "const banner = (name) => <h1 title=\"hi\">{`Hello ${name.toUpperCase()}`}</h1>;\n",
    ]
    /// JSX with a template string whose substitution is code again.
    static let banner = "src/banner.jsx"
    /// Pieces of the banner and the colour each must have; `nil` is plain.
    static let bannerRoles: [(piece: String, role: SyntaxRole?)] = [
        ("const", .keyword), ("banner", .function), ("h1", .keyword), ("title", .parameter), ("\"hi\"", .string),
        ("`Hello", .string), ("${name", nil), ("name.toUpperCase", nil), ("`}", .string),
    ]
    /// Ignored by `.gitignore`: on disk, hidden in the tree until the eye is pressed.
    static let ignored: [String: String] = [".env": "TOKEN=secret\n", "build/out.log": "built\n"]
    /// Folders with nothing the tree shows, one quite empty, one with only `.DS_Store`: never in the tree.
    static let empty = ["drafts", "dust"]
    /// The match Find in files picks: not the first one, which is selected already.
    static let hitName = "\(checkout):3 · SHIPPING_FEE = 5"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/",
            "Sources/DrakkarState/Files/",
            "Sources/DrakkarUI/Components/FileIcons/",
            "Sources/DrakkarUI/Components/TreeControls.swift",
            "Sources/DrakkarUI/Components/TreeActions.swift",
            "Sources/DrakkarUI/Components/ChangeMapScale.swift",
            "Sources/DrakkarUI/Components/MouseReceiver.swift",
            "Sources/DrakkarState/TreeNavigation.swift",
            "Sources/DrakkarCore/Highlight/",
        ),
        summary: "Files: the tree is the disk, the eye shows ignored; edit and ⌘S; ⌘P opens by name; ⇧⌘F opens a match"
    ) { s in
        let repo = try await s.prepare("Make shop: src/, notes.txt, ignored .env and build/, empty drafts/ and dust/") {
            let repo = try await s.disk.makeGitRepository("shop")
            try FileManager.default.createDirectory(at: repo.appending(path: "src"), withIntermediateDirectories: true)
            try await s.disk.commit("Add the shop", writing: files, in: repo)
            try FileManager.default.createDirectory(
                at: repo.appending(path: "build"),
                withIntermediateDirectories: true
            )
            for (path, text) in ignored { try s.disk.write(text, to: path, in: repo) }
            try FileManager.default.createDirectory(
                at: repo.appending(path: "drafts"),
                withIntermediateDirectories: true
            )
            try s.disk.write("x", to: "dust/.DS_Store", in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let shown = try await s.prepare("Read what the tree should show: the root without .git, ignored and empty") {
            try await rootEntries(of: repo, s: s)
        }

        try await s.step("Press ⌘4 (Files)") {
            try s.user.press("4", .command, in: window)
        } expect: {
            try s.check(project.mode == .files, "the Files mode", got: "\(project.mode)")
            try ScenarioCheckFailure.requireEqual(
                s.ui.treeRowNames(in: window).sorted(),
                shown.visible.sorted(),
                "the tree's rows"
            )
        }
        await s.shot("files", of: window)

        try await s.step("Click the eye (Show ignored files)") {
            try s.user.press(try s.ui.treeButton("Show ignored files", in: window))
        } expect: {
            let names = s.ui.treeRowNames(in: window)
            let expected = shown.visible + shown.ignored.map { "\($0) · ignored" }
            try ScenarioCheckFailure.requireEqual(names.sorted(), expected.sorted(), "the tree's rows with ignored")
            // The eye is a toggle: pressed now, it says it hides them.
            _ = try s.ui.treeButton("Hide ignored files", in: window)
        }
        await s.shot("ignored-shown", of: window)

        try await s.step("Click the eye again (Hide ignored files)") {
            try s.user.press(try s.ui.treeButton("Hide ignored files", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                s.ui.treeRowNames(in: window).sorted(),
                shown.visible.sorted(),
                "the tree's rows, ignored hidden again"
            )
        }

        let mode = try s.ui.files(of: project)
        try await s.step("Click \(notes) in the tree") {
            try s.user.press(try s.ui.treeRow(notes, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open in the editor")
            try ScenarioCheckFailure.requireEqual(active.path, notes, "the open file")
            try s.check(active.content == .text, "its text loaded", got: "\(active.content)")
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, notesText, "the editor's text")
        }

        try await s.step("Press Return to go into the editor") {
            s.user.type("\n", in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(
                window.firstResponder === editor,
                "the editor focused",
                got: "\(s.ui.focus(in: window)) focused"
            )
        }

        var edited = ""
        try await s.step("Type “\(typed)”") {
            s.user.type(typed, in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(editor.string.contains(typed), "“\(typed)” in the editor", got: editor.string)
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.buffer, editor.string, "the text the store holds")
            edited = editor.string
        }
        await s.shot("edited", of: window)

        try await s.step("Press ⌘S") {
            try s.user.press("s", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: repo), edited, "\(notes) on disk")
            let active = try s.found(mode.active, "the open file")
            try s.check(!active.isDirty && active.saveState == .saved, "saved", got: "\(active.saveState)")
            _ = try s.ui.treeRow("\(notes) · modified", in: window)
        }

        try await s.step("Press ⌘P (Open File…)") {
            try s.user.press("p", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
            let focused = window.firstResponder as? NSTextView
            try s.check(
                focused.map { !UIProbe.isCodeView($0) } == true,
                "its field focused",
                got: "\(s.ui.focus(in: window)) focused"
            )
        }

        try await s.step("Click an empty spot of the Open file panel") {
            let panel = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
            try s.user.click(at: try UIProbe.emptySpot(of: panel), in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel, still open")
        }

        try await s.step("Type “cart”") {
            s.user.type("cart", in: window)
        } expect: {
            // The rows are drawn; the footer counts them.
            _ = try s.ui.label("1 file in 1 copy", in: window)
        }
        await s.shot("quick-open", of: window)

        try await s.step("Press Return") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(s.ui.quickOpen(in: window) == nil, "the panel closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(mode.active?.path, cart, "the open file")
        }

        try await s.step("Press ⇧⌘F (Find in Files…)") {
            try s.user.press("F", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try requireFieldFocused(in: window, s: s)
        }

        let findPlaceholder = "Type to search in \(mode.name(of: mode.active?.copy ?? mode.copyPath))"
        var placeholder: NSTextField?
        try await s.step("Look at the empty results area") {
        } expect: {
            placeholder = try s.ui.label(findPlaceholder, in: window)
            _ = try s.ui.label("Aa match case · W words · .* regex", in: window)
        }
        await s.shot("find-in-files-empty", of: window)

        try await s.step("Click the empty results area of the Find in files panel") {
            // Above the placeholder: the area itself, not its text.
            let area = try s.found(placeholder?.superview, "the empty results area")
            let point = area.convert(NSPoint(x: area.bounds.midX, y: area.bounds.height / 5), to: nil)
            try s.user.click(at: point, in: window)
        } expect: {
            _ = try s.found(s.ui.findInFiles(in: window), "the Find in files panel, still open")
            try requireFieldFocused(in: window, s: s)
        }

        try await s.step("Type “SHIPPING_FEE”") {
            s.user.type("SHIPPING_FEE", in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let names = (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? []).map(\.name)
            try s.check(names.count == 3, "three matches", got: names.joined(separator: " | "))
            try s.check(names.contains(hitName), "the match “\(hitName)”", got: names.joined(separator: " | "))
            _ = try s.ui.label("3 matches in 2 files", in: window)
            try s.check(s.ui.labels(findPlaceholder, in: window).isEmpty, "the placeholder gone", got: "still shown")
            try requireFieldFocused(in: window, s: s)
        }
        await s.shot("find-in-files", of: window)

        try await s.step("Click the match in \(checkout)") {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try s.user.press(try s.ui.drawnRow(hitName, inListLabeled: "Matches", in: window, inside: panel))
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let hit = try s.ui.drawnRow(hitName, inListLabeled: "Matches", in: window, inside: panel)
            try s.check(hit.object.isAccessibilitySelected?() == true, "the match selected", got: "another one")
            try requireFieldFocused(in: window, s: s)
        }

        try await s.step("Press Return (open in editor)") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(
                s.ui.findInFiles(in: window) == nil,
                "the panel closed",
                got: "still open, \(s.ui.focus(in: window)) focused"
            )
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, checkout, "the open file")
            try ScenarioCheckFailure.requireEqual(active.caret.line, 2, "the caret's line, zero-based")
        }
        await s.shot("opened-at-line", of: window)

        try await s.step("Press ⌘P (Open File…) for the banner") {
            try s.user.press("p", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
        }

        try await s.step("Type “banner”") {
            s.user.type("banner", in: window)
        } expect: {
            _ = try s.ui.label("1 file in 1 copy", in: window)
        }

        try await s.step("Press Return") {
            s.user.type("\n", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(mode.active?.path, banner, "the open file")
            let editor = try s.ui.editorText(in: window)
            for (piece, role) in bannerRoles {
                let found = try s.ui.syntaxRole(of: piece, in: editor)
                try s.check(
                    found == role,
                    "“\(piece)” \(role.map { "\($0)" } ?? "plain")",
                    got: "\(found.map { "\($0)" } ?? "plain")"
                )
            }
        }
        await s.shot("nested-highlight", of: window)

        try await openFileWithoutFiles(s: s)
    }

    /// ⌘P in a project with no files says what to type in place of the empty list.
    private static func openFileWithoutFiles(s: ScenarioContext) async throws {
        let blank = try await s.prepare("Make blank: a repository whose only commit removed its last file") {
            let blank = try await s.disk.makeGitRepository("blank")
            _ = try await s.disk.git(["rm", "-q", "README.md"], in: blank)
            _ = try await s.disk.git(["commit", "-q", "-m", "Remove the readme"], in: blank)
            return blank
        }
        let window = try await s.openProject(blank)
        let project = try s.ui.project(at: blank)

        try await s.step("Press ⌘4 (Files)") {
            try s.user.press("4", .command, in: window)
        } expect: {
            try s.check(project.mode == .files, "the Files mode", got: "\(project.mode)")
            // ⌘P shows the panel in the window of the project's Files view: wait for it to be on screen.
            try s.check(
                s.ui.views(in: window).contains { $0 is FilesSidebarView },
                "the Files tree on screen",
                got: s.ui.summary(of: window)
            )
        }

        try await s.step("Press ⌘P (Open File…)") {
            try s.user.press("p", .command, in: window)
        } expect: {
            let panel = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
            let placeholder = try s.ui.label("Type a file name or path", in: window, inside: panel)
            try s.check(
                panel.bounds.contains(panel.convert(placeholder.frame, from: placeholder.superview)),
                "the placeholder inside the panel",
                got: "cut off"
            )
        }
        await s.shot("open-file-empty", of: window)

        try await s.step("Type “x”") {
            s.user.type("x", in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
            try s.check(
                s.ui.labels("Type a file name or path", in: window).isEmpty,
                "the placeholder gone",
                got: "still shown"
            )
        }
    }

    /// Fails unless a panel's field, not the editor, has the keyboard.
    private static func requireFieldFocused(in window: NSWindow, s: ScenarioContext) throws {
        let focused = window.firstResponder as? NSTextView
        try s.check(
            focused.map { !UIProbe.isCodeView($0) } == true,
            "the panel's field focused",
            got: "\(s.ui.focus(in: window)) focused"
        )
    }

    /// The names the tree's root should show, split into the ones always shown and the ones git ignores:
    /// what is on disk without `.git`, `.DS_Store` and the empty folders, a folder with its `/`.
    private static func rootEntries(of repo: URL, s: ScenarioContext) async throws -> (
        visible: [String], ignored: [String]
    ) {
        let manager = FileManager.default
        let names = try manager.contentsOfDirectory(atPath: repo.path(percentEncoded: false))
            .filter { $0 != ".git" && $0 != ".DS_Store" && !empty.contains($0) }
            .map { name -> String in
                var folder: ObjCBool = false
                manager.fileExists(atPath: repo.appending(path: name).path(percentEncoded: false), isDirectory: &folder)
                return folder.boolValue ? name + "/" : name
            }
        let status = try await s.disk.git(["status", "--porcelain", "--ignored"], in: repo)
        let ignored = Set(status.split(separator: "\n").filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) })
        return (names.filter { !ignored.contains($0) }, names.filter { ignored.contains($0) })
    }
}
