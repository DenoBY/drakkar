#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The Files mode: the tree is the folder on disk, what git ignores in olive, excluded folders (`build`,
/// `node_modules`) hidden until the eye shows them, olive too, and no empty folders; a file opened from the tree,
/// edited and saved with ⌘S; ⇧⌘O opens a file by part of its name, or by a pasted absolute `path:line:column` on that
/// line, lists folders too, ↵ on one showing it open and selected in the tree, and only folders for a query ending
/// with `/`; ⇧⌘F finds a line, Directory shows the folder's field with the keyboard in it and In project hides it, a
/// click picks the match and
/// Return opens the file on that line; both find what git ignores and skip excluded folders until Include excluded is
/// ticked; a click on an empty spot of either panel keeps it open; code nested
/// in code — a template string in JSX — is coloured by what it is; ⇧⌘O in a project without files says what
/// to type; a dropped final line break is a removal under the last line and a note in Review's diff;
/// Rollback… in Git › of the tree's menu takes a file back; Rename… there opens a popup over the window, says in red when the
/// name is taken and renames on disk with ↵, the tree's rows keeping their height; Esc leaves the name alone and the
/// keyboard goes back to the tree; New file… on a folder creates a file on its typed path and opens it, the keyboard in its editor.
enum FilesEditorScenario {
    static let notes = "notes.txt"
    static let cart = "src/cart.py"
    static let checkout = "src/checkout.py"
    static let notesText = "first line\n"
    static let typed = "hello "
    static let files: [String: String] = [
        ".gitignore": ".env\nbuild/\nlogs/\nnode_modules/\n",
        notes: notesText,
        cart: "from src.checkout import SHIPPING_FEE\n\n\ndef total(items):\n    return sum(items) + SHIPPING_FEE\n",
        checkout: "\"\"\"Checkout.\"\"\"\n\nSHIPPING_FEE = 5\n",
        banner: "const banner = (name) => <h1 title=\"hi\">{`Hello ${name.toUpperCase()}`}</h1>;\n",
        dotenv: "PRODUCTION=false\nAPI_URL=https://shop.by/api/v1\n",
    ]
    /// A .env file, coloured line by line without a grammar.
    static let dotenv = "config/.env.example"
    /// Pieces of the .env file and the colour each must keep after a comment is typed and erased.
    static let dotenvRoles: [(piece: String, role: SyntaxRole?)] = [
        ("PRODUCTION", .keyword), ("false", .string), ("API_URL", .keyword), ("https://shop.by/api/v1", .string),
    ]
    /// JSX with a template string whose substitution is code again.
    static let banner = "src/banner.jsx"
    /// Pieces of the banner and the colour each must have; `nil` is plain.
    static let bannerRoles: [(piece: String, role: SyntaxRole?)] = [
        ("const", .keyword), ("banner", .function), ("h1", .markupTag), ("title", .markupAttribute),
        ("\"hi\"", .string), ("`Hello", .string), ("${name", nil), ("name.toUpperCase", nil), ("`}", .string),
    ]
    /// Ignored by `.gitignore`: `.env` and `logs/` shown olive, `build/` and `node_modules/` excluded besides, so
    /// hidden in the tree until the eye is pressed.
    static let ignored: [String: String] = [
        ".env": "TOKEN=secret\n", "build/out.log": "built\n", "logs/app.log": "started\n",
        "node_modules/left-pad/index.js": "module.exports = pad;\n",
    ]
    /// The ignored folders the tree hides by name until the eye is pressed: `build` at the root, `node_modules`
    /// anywhere.
    static let excluded = ["build/", "node_modules/"]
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
            "Sources/DrakkarUI/Components/InlineRename.swift",
            "Sources/DrakkarState/TreeNavigation.swift",
            "Sources/DrakkarCore/Highlight/",
            "Sources/Drakkar/Debug/Scenarios/OpenPanelProbe.swift",
        ).adding(Scenarios.hostFiles),
        summary:
            "Files: the tree is the disk, ignored in its colour, the eye shows excluded; edit and ⌘S; "
            + "⇧⌘O opens by name or path:line; ⇧⌘F opens a match; Rename… and New file… of the tree: popup, "
            + "taken name in red, ↵ on disk, the tree's rows keep their height"
    ) { s in
        let repo = try await s.prepare(
            "Make shop: src/, notes.txt, ignored .env, logs/, build/ and node_modules/, empty drafts/ and dust/"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            try FileManager.default.createDirectory(at: repo.appending(path: "src"), withIntermediateDirectories: true)
            try await s.disk.commit("Add the shop", writing: files, in: repo)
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
        let shown = try await s.prepare("Read what the tree should show: the root without .git and empty folders") {
            try await rootEntries(of: repo, s: s)
        }

        let mode = try s.ui.files(of: project)
        // Ignored ones show by default, named and drawn as ignored; excluded ones only with the eye pressed.
        let byDefault = shown.visible + shown.ignored.map { "\($0) · ignored" }
        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(
                project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown,
                "the Files panel",
                got: "\(project.viewState.mode)"
            )
            try ScenarioCheckFailure.requireEqual(
                s.ui.treeRowNames(in: window).sorted(),
                byDefault.sorted(),
                "the tree's rows: ignored in its colour, excluded hidden"
            )
            try requireIgnored(shown.ignored, in: mode, s: s)
        }
        await s.shot("files", of: window)

        try await s.step("Click the eye (Show excluded folders)") {
            try s.user.press(try s.ui.treeButton("Show excluded folders", in: window))
        } expect: {
            let names = s.ui.treeRowNames(in: window)
            let expected = byDefault + shown.excluded.map { "\($0) · excluded" }
            try ScenarioCheckFailure.requireEqual(names.sorted(), expected.sorted(), "the tree's rows with excluded")
            try requireIgnored(shown.ignored + shown.excluded, in: mode, s: s)
            // The eye is a toggle: pressed now, it says it hides them.
            _ = try s.ui.treeButton("Hide excluded folders", in: window)
        }
        await s.shot("excluded-shown", of: window)

        try await s.step("Click the eye again (Hide excluded folders)") {
            try s.user.press(try s.ui.treeButton("Hide excluded folders", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                s.ui.treeRowNames(in: window).sorted(),
                byDefault.sorted(),
                "the tree's rows, excluded hidden again"
            )
        }

        try await s.step("Click \(notes) in the tree") {
            try s.user.press(try s.ui.treeRow(notes, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open in the editor")
            try ScenarioCheckFailure.requireEqual(active.path, notes, "the open file")
            try s.check(active.content == .text, "its text loaded", got: "\(active.content)")
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, notesText, "the editor's text")
        }

        try await s.pressReturnIntoEditor(in: window)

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

        // Focus Pane › Left has the same keys: off outside a terminal, it leaves them to the editor.
        var caret = 0
        try await s.step("Press ⇧⌘← (select to the start of the line)") {
            caret = try s.ui.editorText(in: window).selectedRange().location
            try s.user.pressPastMenu(String(Arrow.left), [.command, .shift], in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            let lineStart = (editor.string as NSString).lineRange(for: NSRange(location: caret, length: 0)).location
            try ScenarioCheckFailure.requireEqual(
                editor.selectedRange(),
                NSRange(location: lineStart, length: caret - lineStart),
                "the selection from the line's start to the caret"
            )
        }

        try await s.step("Press ⌘S") {
            try s.user.press("s", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: repo), edited, "\(notes) on disk")
            let active = try s.found(mode.active, "the open file")
            try s.check(!active.isDirty && active.saveState == .saved, "saved", got: "\(active.saveState)")
            _ = try s.ui.treeRow("\(notes) · modified", in: window)
        }

        try await s.step("Press ⇧⌘O (Open File…)") {
            try s.user.press("O", .command, in: window)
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
        try await findInFilesScope(repo: repo, window: window, s: s)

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

        try await openPastedPathAtLine(repo: repo, window: window, project: project, s: s)
        try await openFileIgnoredAndExcluded(window: window, project: project, s: s)
        try await findInFilesIgnoredAndExcluded(window: window, project: project, s: s)

        try await s.step("Press ⇧⌘O (Open File…) for the banner") {
            try s.user.press("O", .command, in: window)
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

        try await s.step("Press ⇧⌘O (Open File…) for the .env file") {
            try s.user.press("O", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
        }

        try await s.step("Type “env.example” and press Return") {
            s.user.type("env.example\n", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(mode.active?.path, dotenv, "the open file")
            try checkRoles(dotenvRoles, in: s.ui.editorText(in: window), s: s)
        }

        try await s.step("Type “# note”, press Return, then Backspace until the comment is gone") {
            s.user.type("# note\n" + String(repeating: "\u{7f}", count: 7), in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, files[dotenv], "the text")
            try checkRoles(dotenvRoles, in: editor, s: s)
        }
        await s.shot("dotenv-after-comment", of: window)

        try await s.step("Press ⌘↓ to the end of the file, type “# коммент”, press Backspace once") {
            s.user.pressInFocus(String(Arrow.down), .command, in: window)
            s.user.type("# коммент", in: window)
            s.user.type("\u{7f}", in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try checkRoles(dotenvRoles + [("# коммен", .comment)], in: editor, s: s)
        }

        try await finalLineBreakAndRollback(repo: repo, window: window, project: project, s: s)
    }

    /// Drops the .env file's final line break: the gutter marks a removal under the last line, not a change of
    /// it, and Review's diff says "no newline at end of file"; Rollback… in the tree's menu takes the file back.
    private static func finalLineBreakAndRollback(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        let mode = try s.ui.files(of: project)
        let original = try s.found(files[dotenv], "the .env text")
        let bare = String(original.dropLast())
        let row = "\(dotenv) · modified"
        try await s.step("Press Backspace until the comment and the final line break are gone") {
            s.user.type(String(repeating: "\u{7f}", count: "# коммен".count + 1), in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.ui.editorText(in: window).string, bare, "the text")
            // Autosave writes it: Review and Rollback read the file on disk.
            try ScenarioCheckFailure.requireEqual(try s.disk.read(dotenv, in: repo), bare, "\(dotenv) on disk")
            let changes = try s.found(mode.active?.gitChanges.summary, "the change bars").lines
            try ScenarioCheckFailure.requireEqual(
                changes.map { "\($0.kind) \($0.lines)" },
                ["removed 3...3"],
                "one removal under line 2, line 2 itself unmarked"
            )
            _ = try s.ui.treeRow(row, in: window)
        }
        await s.shot("dotenv-no-final-newline", of: window)

        try await s.step("Right-click \(dotenv) in the tree") {
            try s.user.rightClick(try s.ui.treeRow(row, in: window))
        } expect: {
            _ = try s.ui.menuItem("Open in Review", in: window)
        }

        try await s.step("Click Open in Review") {
            try s.user.press(try s.ui.menuItem("Open in Review", in: window))
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            let diff = try s.ui.diffView(in: window)
            let shown = try s.found(diff.document, "a file in the diff")
            try ScenarioCheckFailure.requireEqual(shown.diff.change.path, dotenv, "the file in the diff")
            let noted = diff.rows.compactMap(\.line).filter(\.endsWithoutLineBreak)
            try ScenarioCheckFailure.requireEqual(
                noted.map { "\($0.kind) \($0.newNumber ?? 0)" },
                ["added 2"],
                "“no newline at end of file” only on the new line 2"
            )
        }
        await s.shot("review-no-final-newline", of: window)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(
                project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown,
                "the Files panel",
                got: "\(project.viewState.mode)"
            )
            _ = try s.ui.treeRow(row, in: window)
        }

        try await s.step("Click \(dotenv) in the tree: its editor in front of the diff") {
            try s.user.press(try s.ui.treeRow(row, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try s.check(active.path.hasSuffix(dotenv), "\(dotenv) in front", got: active.path)
            _ = try s.ui.editorText(in: window)
        }

        try await s.step("Right-click \(dotenv) in the tree") {
            try s.user.rightClick(try s.ui.treeRow(row, in: window))
        } expect: {
            let item = try s.ui.menuItem("Git", in: window)
            try s.check(item.isAccessibilityEnabled(), "Git enabled", got: "disabled")
            // In a group of its own right before Rename… and Delete….
            let below = try s.ui.menuItem("Rename…", in: window).convert(NSPoint.zero, to: nil).y
            try s.check(item.convert(NSPoint.zero, to: nil).y > below, "Git above Rename…", got: "below it")
            let rollback = try? s.ui.menuItem("Rollback…", in: window)
            try s.check(rollback == nil, "Rollback… only in Git ›", got: "in the menu")
        }

        try await s.step("Click Git") {
            try s.user.press(try s.ui.menuItem("Git", in: window))
        } expect: {
            let item = try s.ui.menuItem("Rollback…", in: window)
            try s.check(item.isAccessibilityEnabled(), "Rollback… enabled", got: "disabled")
            try s.check(item.window !== window, "Rollback… in the submenu's window", got: "in the menu")
        }
        await s.shot("tree-rollback-menu", of: window)

        try await s.step("Click Rollback…") {
            try s.user.press(try s.ui.menuItem("Rollback…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Rollback changes", in: window)
            try s.ui.requireDialogFits(dialog, in: window)
            // Every uncommitted file of the copy is listed; only this one is checked.
            _ = try s.ui.label("1 modified", in: window, inside: dialog)
            try s.check(
                try s.ui.button("Rollback", in: window, inside: dialog).isEnabled,
                "Rollback enabled",
                got: "disabled"
            )
        }
        await s.shot("tree-rollback-dialog", of: window)

        try await s.step("Click Rollback") {
            let dialog = try s.ui.requireDialog("Rollback changes", in: window)
            try s.user.press(try s.ui.button("Rollback", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Rollback changes", in: window) == nil, "the dialog closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(dotenv, in: repo), original, "\(dotenv) on disk")
            let notesNow = try s.disk.read(notes, in: repo)
            try s.check(notesNow != notesText, "\(notes), unchecked, still edited", got: "rolled back too")
            try ScenarioCheckFailure.requireEqual(try s.ui.editorText(in: window).string, original, "the editor's text")
            try s.check(
                mode.active?.gitChanges.summary?.lines.isEmpty == true,
                "no change bars",
                got: "\(mode.active?.gitChanges.summary?.lines ?? [])"
            )
            _ = try s.ui.treeRow(dotenv, in: window)
        }

        try await renameInTree(repo: repo, window: window, project: project, s: s)

        try await s.step("Right-click \(dotenv) in the tree again") {
            try s.user.rightClick(try s.ui.treeRow(dotenv, in: window))
        } expect: {
            _ = try s.ui.menuItem("Git", in: window)
        }

        try await s.step("Click Git") {
            try s.user.press(try s.ui.menuItem("Git", in: window))
        } expect: {
            let item = try s.ui.menuItem("Rollback…", in: window)
            try s.check(!item.isAccessibilityEnabled(), "Rollback… greyed: nothing uncommitted", got: "enabled")
        }

        try await openFileWithoutFiles(s: s)
        try await openFileFolders(s: s)
    }

    /// Open file lists folders with files; ↵ on a folder shows the Files panel with the folder selected and open,
    /// the keyboard in the tree; a query ending with `/` lists folders only.
    ///
    /// A folder the tree leaves out (`tools/`, only `node_modules` inside), shown later by the eye, neither moves the
    /// cursor nor takes the keyboard.
    private static func openFileFolders(s: ScenarioContext) async throws {
        let web = try await s.prepare(
            "Make web: app/, config/app.php, resources/js/app.js, resources/views/app/, ignored public/build/app/, "
                + "ignored tools/node_modules/left-pad/"
        ) {
            let web = try await s.disk.makeGitRepository("web")
            try await s.disk.commit(
                "Add the app",
                writing: [
                    ".gitignore": "public/build/\nnode_modules/\n",
                    "app/Models/User.php": "<?php\n",
                    "app/Providers/AppServiceProvider.php": "<?php\n",
                    "config/app.php": "<?php\n",
                    "resources/js/app.js": "import './bootstrap';\n",
                    "resources/views/app/layout.blade.php": "<html></html>\n",
                ],
                in: web
            )
            try s.disk.write("body {}\n", to: "public/build/app/main.css", in: web)
            try s.disk.write("module.exports = {};\n", to: "tools/node_modules/left-pad/index.js", in: web)
            return web
        }
        let window = try await s.openProject(web)
        let project = try s.ui.project(at: web)
        let mode = try s.ui.files(of: project)
        let showHint = { () -> Bool in
            s.ui.views(in: window).compactMap { $0 as? NSTextField }.contains {
                $0.stringValue.hasPrefix("↵ show in Files")
            }
        }

        try await s.step("Press ⇧⌘O (Open File…), the Files panel hidden") {
            try s.user.press("O", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
            try s.check(!project.viewState.isFilesPanelShown, "the Files panel hidden", got: "shown")
        }

        try await s.step("Type “app”") {
            s.user.type("app", in: window)
        } expect: {
            _ = try s.ui.label("6 matches · 1 ignored", in: window)
            try s.check(showHint(), "“↵ show in Files” on the app folder, the first row", got: "another hint")
        }
        await s.shot("open-file-folders", of: window)

        try await s.step("Press Return on the app folder") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(s.ui.quickOpen(in: window) == nil, "the panel closed", got: "still open")
            try s.check(project.viewState.isFilesPanelShown, "the Files panel shown", got: "hidden")
            let row = try s.ui.treeRow("app/", in: window)
            try s.check(row.isAccessibilitySelected(), "app/ selected in the tree", got: "not selected")
            try s.check(mode.expanded[mode.copyPath]?.contains("app") == true, "app/ open", got: "closed")
            _ = try s.ui.treeRow("app/Models/", in: window)
            _ = try s.ui.treeRow("app/Providers/", in: window)
            let focused = window.firstResponder as? NSView
            try s.check(
                focused.map { sequence(first: $0, next: \.superview).contains { $0 is FilesSidebarView } } == true,
                "the tree has the keyboard",
                got: "\(s.ui.focus(in: window)) focused"
            )
        }
        await s.shot("open-file-folder-shown", of: window)

        try await s.step("Press ⇧⌘O (Open File…) and type “app/”") {
            try s.user.press("O", .command, in: window)
            s.user.type("app/", in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
            _ = try s.ui.label("3 folders · 1 ignored", in: window)
        }
        await s.shot("open-file-folders-only", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.quickOpen(in: window) == nil, "the panel closed", got: "still open")
        }

        try await openFileLeftOutFolder(window: window, mode: mode, s: s)
    }

    /// ↵ on a folder the tree leaves out shows no row; the eye shows it later without the cursor or the keyboard.
    private static func openFileLeftOutFolder(window: NSWindow, mode: FilesStore, s: ScenarioContext) async throws {
        let inTree = { () -> Bool in
            let focused = window.firstResponder as? NSView
            return focused.map { sequence(first: $0, next: \.superview).contains { $0 is FilesSidebarView } } == true
        }
        try await s.step("Press ⇧⌘O (Open File…), type “config/app.php” and press Return") {
            try s.user.press("O", .command, in: window)
            s.user.type("config/app.php\n", in: window)
        } expect: {
            try s.check(s.ui.quickOpen(in: window) == nil, "the panel closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(mode.active?.path, "config/app.php", "the open file")
            _ = try s.ui.editorText(in: window)
        }

        try await s.step("Click in the editor") {
            try s.user.focus(try s.ui.editorText(in: window))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the editor has the keyboard", got: s.ui.focus(in: window))
        }

        try await s.step("Press ⇧⌘O twice (Include excluded) and type “tools/”") {
            try s.user.press("O", .command, in: window)
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
            try s.user.press("O", .command, in: window)
            s.user.type("tools/", in: window)
        } expect: {
            try s.check(mode.quickOpenIncludesExcluded, "Include excluded on", got: "off")
            let folderHint = s.ui.views(in: window).compactMap { $0 as? NSTextField }.contains {
                $0.stringValue.hasPrefix("↵ show in Files")
            }
            try s.check(folderHint, "“↵ show in Files” on the tools folder, the first row", got: "another hint")
        }

        try await s.step("Press Return on the tools folder") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(s.ui.quickOpen(in: window) == nil, "the panel closed", got: "still open")
            try s.check(mode.expanded[mode.copyPath]?.contains("tools") == true, "tools/ open", got: "closed")
            try s.check(mode.listings[mode.copyPath]?.contents["tools"] != nil, "tools/ read", got: "not yet")
            let rows = s.ui.treeRowNames(in: window)
            let shown = rows.contains { $0.hasPrefix("tools/") }
            try s.check(!shown, "no tools/ row: only excluded inside", got: "\(rows)")
        }

        try await s.step("Click the eye (Show excluded folders)") {
            try s.user.press(try s.ui.treeButton("Show excluded folders", in: window))
        } expect: {
            let row = try s.ui.treeRow("tools/ · ignored", in: window)
            try s.check(!row.isAccessibilitySelected(), "tools/ not selected", got: "selected")
            try s.check(!inTree(), "the tree without the keyboard", got: "\(s.ui.focus(in: window)) focused")
        }
    }

    /// Renames and creates files from the tree's menu through its popup.
    ///
    /// Rename… in the tree's menu opens a popup over the window, the name selected and Rename off, while the tree's
    /// rows keep their height; a taken name is said in red and ↵ leaves the popup open; a free name and ↵ rename the
    /// file on disk, its text kept, and the keyboard is back in the tree on the renamed row. Esc takes a rename back.
    /// New file… on a folder opens the popup with the folder in its title.
    private static func renameInTree(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        let renamed = "todo.txt"
        let taken = ".gitignore"
        let text = try s.disk.read(notes, in: repo)
        let title = "Rename file '\(notes)'"
        let rowHeights = s.ui.treeRows(in: window).map(\.frame.height)
        try s.check(Set(rowHeights).count == 1, "the tree's rows of one height", got: "\(rowHeights)")
        try await s.step("Right-click \(notes) in the tree") {
            try s.user.rightClick(try s.ui.treeRow("\(notes) · modified", in: window))
        } expect: {
            _ = try s.ui.menuItem("Rename…", in: window)
        }

        try await s.step("Click Rename…") {
            try s.user.press(try s.ui.menuItem("Rename…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(field.string, notes, "the name field")
            try ScenarioCheckFailure.requireEqual(
                field.selectedRange(),
                NSRange(location: 0, length: (notes as NSString).length),
                "the name selected"
            )
            _ = try s.ui.label("↵ rename · Esc cancel", in: window, inside: dialog)
            let rename = try s.ui.button("Rename", in: window, inside: dialog)
            try s.check(!rename.isEnabled, "Rename off while the name is the same", got: "on")
            try ScenarioCheckFailure.requireEqual(
                s.ui.treeRows(in: window).map(\.frame.height),
                rowHeights,
                "row heights"
            )
        }
        await s.shot("tree-rename", of: window)

        try await s.step("Type \(taken), which is taken") {
            s.user.type(taken, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            _ = try s.ui.label("\(taken) already exists", in: window, inside: dialog)
            let rename = try s.ui.button("Rename", in: window, inside: dialog)
            try s.check(!rename.isEnabled, "Rename off for a taken name", got: "on")
        }
        await s.shot("tree-rename-taken", of: window)

        try await s.step("Press Return on the taken name") {
            s.user.type("\n", in: window)
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
            _ = try s.disk.read(notes, in: repo)
        }

        try await s.step("Select the name, type \(renamed) and press Return") {
            try s.user.press("a", .command, in: window)
            s.user.type("\(renamed)\n", in: window)
        } expect: {
            try s.check(!s.disk.exists(repo.appending(path: notes)), "\(notes) gone from disk", got: "still there")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(renamed, in: repo), text, "\(renamed) on disk")
            try s.check(s.ui.dialog(title, in: window) == nil, "the popup closed", got: "still open")
            let rows = s.ui.treeRows(in: window)
            let row = rows.first { $0.accessibilityLabel()?.hasPrefix(renamed) == true }
            let shown = try s.found(row, "a tree row \(renamed)")
            try ScenarioCheckFailure.requireEqual(
                rows.map(\.frame.height),
                rows.map { _ in rowHeights[0] },
                "row heights"
            )
            try s.check(window.firstResponder is NSTableView, "the keyboard in the tree", got: s.ui.focus(in: window))
            try ScenarioCheckFailure.requireEqual(
                (shown as? Surface)?.background,
                Theme.Color.surfaceSelected,
                "the renamed row lit"
            )
        }

        let renamedTitle = "Rename file '\(renamed)'"
        try await s.step("Right-click \(renamed) in the tree") {
            let row = s.ui.treeRows(in: window).first { $0.accessibilityLabel()?.hasPrefix(renamed) == true }
            try s.user.rightClick(try s.found(row, "a tree row \(renamed)"))
        } expect: {
            _ = try s.ui.menuItem("Rename…", in: window)
        }

        try await s.step("Click Rename…") {
            try s.user.press(try s.ui.menuItem("Rename…", in: window))
        } expect: {
            _ = try s.ui.requireDialog(renamedTitle, in: window)
            try s.check(window.firstResponder is NSTextView, "the name field focused", got: s.ui.focus(in: window))
        }

        try await s.step("Type another name and press Esc") {
            s.user.type("other.txt", in: window)
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog(renamedTitle, in: window) == nil, "the popup closed", got: "still open")
            try s.check(!s.disk.exists(repo.appending(path: "other.txt")), "no other.txt on disk", got: "it is there")
            _ = try s.disk.read(renamed, in: repo)
            try s.check(window.firstResponder is NSTableView, "the keyboard in the tree", got: s.ui.focus(in: window))
        }

        try await newFileInTree(repo: repo, window: window, project: project, heights: rowHeights[0], s: s)
    }

    /// New file… on `src/` titles the popup with the folder, an empty field and Create off; a taken name is said in red
    /// and `deep/new.py` creates the folder and the file, which opens in a tab.
    private static func newFileInTree(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        heights: CGFloat,
        s: ScenarioContext
    ) async throws {
        let mode = try s.ui.files(of: project)
        let folder = "src"
        let taken = "cart.py"
        let created = "deep/new.py"
        try await s.step("Right-click \(folder)/ in the tree") {
            try s.user.rightClick(try s.ui.treeRow("\(folder)/", in: window))
        } expect: {
            _ = try s.ui.menuItem("New file…", in: window)
        }

        try await s.step("Click New file…") {
            try s.user.press(try s.ui.menuItem("New file…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("New file", in: window)
            _ = try s.ui.label(folder, in: window, inside: dialog)
            _ = try s.ui.label("↵ create · Esc cancel", in: window, inside: dialog)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(field.string, "", "the name field")
            try s.check(
                (try? s.ui.checkbox("Update references", in: window, inside: dialog)) == nil,
                "no Update references",
                got: "it is there"
            )
            let create = try s.ui.button("Create", in: window, inside: dialog)
            try s.check(!create.isEnabled, "Create off while the field is empty", got: "on")
        }
        await s.shot("tree-new-file", of: window)

        try await s.step("Type \(taken), which is taken") {
            s.user.type(taken, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("New file", in: window)
            _ = try s.ui.label("\(taken) already exists in \(folder)", in: window, inside: dialog)
            let create = try s.ui.button("Create", in: window, inside: dialog)
            try s.check(!create.isEnabled, "Create off for a taken name", got: "on")
        }

        try await s.step("Select the name, type \(created) and press Return") {
            try s.user.press("a", .command, in: window)
            s.user.type("\(created)\n", in: window)
        } expect: {
            try s.check(s.ui.dialog("New file", in: window) == nil, "the popup closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(try s.disk.read("\(folder)/\(created)", in: repo), "", "the new file")
            try ScenarioCheckFailure.requireEqual(mode.active?.path, "\(folder)/\(created)", "the open file")
            let rows = s.ui.treeRows(in: window)
            // The tree reloads after the file appears on disk: until its rows are back there is nothing to measure.
            try s.check(!rows.isEmpty, "the tree's rows", got: "none yet")
            try ScenarioCheckFailure.requireEqual(
                rows.map(\.frame.height),
                rows.map { _ in heights },
                "row heights"
            )
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the new file's editor focused", got: s.ui.focus(in: window))
        }
    }

    /// Fails when a piece of the editor's text is not coloured as `roles` says.
    private static func checkRoles(
        _ roles: [(piece: String, role: SyntaxRole?)],
        in editor: NSTextView,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        for (piece, role) in roles {
            let found = try s.ui.syntaxRole(of: piece, in: editor)
            try s.check(
                found == role,
                "“\(piece)” \(role.map { "\($0)" } ?? "plain")",
                got: "\(found.map { "\($0)" } ?? "plain")"
            )
        }
    }

    /// A path pasted into Open file as a stack trace writes it, quoted, absolute and with `:line:column`,
    /// opens that file with the caret there.
    private static func openPastedPathAtLine(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        let mode = try s.ui.files(of: project)
        let pasted = "\"\(repo.appending(path: cart).path(percentEncoded: false)):5:12\""
        try await s.step("Press ⇧⌘O (Open File…) for a pasted path") {
            try s.user.press("O", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
        }

        try await s.step("Type \(pasted) and press Return") {
            s.user.type(pasted + "\n", in: window)
        } expect: {
            try s.check(s.ui.quickOpen(in: window) == nil, "the panel closed", got: "still open")
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, cart, "the open file")
            try ScenarioCheckFailure.requireEqual(
                active.caret,
                BufferPosition(line: 4, column: 11),
                "the caret at line 5, column 12, zero-based"
            )
        }
        await s.shot("opened-pasted-path", of: window)
    }

    /// Open file finds what git ignores (`logs/app.log`), olive and counted as ignored, and leaves out excluded
    /// folders (`node_modules`) until ⇧⌘O again ticks Include excluded; ⇧⌘O once more clears it.
    private static func openFileIgnoredAndExcluded(
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        let mode = try s.ui.files(of: project)
        let copy = mode.copyPath
        let ignored = "logs/app.log"
        let excluded = "node_modules/left-pad/index.js"
        let nothing = "0 files in 0 copies"
        try await s.step("Press ⇧⌘O (Open File…) for an ignored file") {
            try s.user.press("O", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.quickOpen(in: window), "the Open file panel")
            try requireFieldFocused(in: window, s: s)
        }

        try await s.step("Type “app.log”") {
            s.user.type("app.log", in: window)
        } expect: {
            _ = try s.ui.label("1 file · 1 ignored", in: window)
            let listed = mode.ignoredFiles[copy] ?? []
            try s.check(listed.contains(ignored), "\(ignored) among the ignored files", got: "\(listed)")
            try s.check(!listed.contains(excluded), "\(excluded) left out", got: "\(listed)")
        }
        await s.shot("open-file-ignored", of: window)

        try await s.step("Erase it and type “left-pad/index”, a path: the name alone is index.js") {
            s.user.type(String(repeating: "\u{7f}", count: "app.log".count) + "left-pad/index", in: window)
        } expect: {
            // In node_modules, an excluded folder: not offered without Include excluded.
            _ = try s.ui.label(nothing, in: window)
        }

        try await s.step("Press ⇧⌘O again (Include excluded)") {
            try s.user.press("O", .command, in: window)
        } expect: {
            let panel = try s.found(s.ui.quickOpen(in: window), "the Open file panel, still open")
            try s.check(mode.quickOpenIncludesExcluded, "Include excluded on", got: "off")
            let box = try s.ui.checkbox("Include excluded", in: window, inside: panel)
            try s.check(box.isOn, "the box ticked", got: "clear")
            _ = try s.ui.label("1 file · 1 ignored", in: window)
            let listed = mode.ignoredFiles[copy] ?? []
            try s.check(listed.contains(excluded), "\(excluded) among the ignored files", got: "\(listed)")
        }
        await s.shot("open-file-excluded", of: window)

        try await s.step("Press ⇧⌘O once more (Include excluded off)") {
            try s.user.press("O", .command, in: window)
        } expect: {
            try s.check(!mode.quickOpenIncludesExcluded, "Include excluded off", got: "on")
            _ = try s.ui.label(nothing, in: window)
        }

        try await s.step("Erase it and type “app.log”") {
            s.user.type(String(repeating: "\u{7f}", count: "left-pad/index".count) + "app.log", in: window)
        } expect: {
            _ = try s.ui.label("1 file · 1 ignored", in: window)
        }

        try await s.step("Press Return") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(s.ui.quickOpen(in: window) == nil, "the panel closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(mode.active?.path, ignored, "the open file")
            // The editor shows it on the next pass: the next panel opens after that.
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                Self.ignored[ignored],
                "the editor's text"
            )
        }
    }

    /// Directory in Find in files shows the folder's field with the keyboard in it, and the project is still searched
    /// while it is empty; In project hides the field and gives the keyboard back to the query.
    private static func findInFilesScope(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        let matches = "3 matches in 2 files"
        try await s.step("Click Directory in the Find in files panel") {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try s.user.press(try scopeSegment("Directory", in: panel, s: s))
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let folder = try folderField(in: panel, s: s)
            try s.check(!folder.isHiddenOrHasHiddenAncestor, "the folder's field shown", got: "hidden")
            try s.check(folder.frame.width > 0, "the folder's field laid out", got: "\(folder.frame)")
            try requireFocused(folder, "the folder's field", in: window, s: s)
            _ = try s.ui.label(matches, in: window, inside: panel)
        }
        await s.shot("find-in-files-directory", of: window)
        try await chooseFolder(typed: nil, opensIn: repo, window: window, s: s)
        try await s.step("Type “src/” in the folder's field") {
            s.user.type("src/", in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try ScenarioCheckFailure.requireEqual(try folderField(in: panel, s: s).stringValue, "src/", "the folder")
        }
        try await chooseFolder(typed: "src/", opensIn: repo.appending(path: "src"), window: window, s: s)

        try await s.step("Click In project in the Find in files panel") {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try s.user.press(try scopeSegment("In project", in: panel, s: s))
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let folder = try folderField(in: panel, s: s)
            try s.check(folder.isHiddenOrHasHiddenAncestor, "the folder's field hidden", got: "shown")
            let query = try s.found(
                UIProbe.subtree(panel).compactMap { $0 as? NSTextField }.first { $0.stringValue == "SHIPPING_FEE" },
                "the query field"
            )
            try requireFocused(query, "the query field", in: window, s: s)
            _ = try s.ui.label(matches, in: window, inside: panel)
        }
    }

    /// The folder icon of Directory opens the folder chooser in `folder`, not where an open panel was last; Cancel
    /// leaves the typed folder as it was.
    private static func chooseFolder(
        typed: String?,
        opensIn folder: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let field = typed.map { "with “\($0)” typed" } ?? "with nothing typed"
        try await OpenPanelProbe.open(
            "Click the folder icon of the folder's field, \(field)",
            showing: folder,
            over: window,
            s: s
        ) {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try s.user.press(
                try s.found(
                    UIProbe.subtree(panel).first { $0.accessibilityLabel() == "Choose folder…" },
                    "the folder icon"
                )
            )
        } afterCancel: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try ScenarioCheckFailure.requireEqual(
                try folderField(in: panel, s: s).stringValue,
                typed ?? "",
                "the folder's field"
            )
        }
    }

    private static func scopeSegment(_ title: String, in panel: NSView, s: ScenarioContext) throws -> NSView {
        try s.found(
            UIProbe.subtree(panel).first { $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == title },
            "the segment \(title)"
        )
    }

    private static func folderField(in panel: NSView, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            UIProbe.subtree(panel).compactMap { $0 as? NSTextField }
                .first { $0.placeholderAttributedString?.string == "folder/" },
            "the folder's field"
        )
    }

    /// The keyboard is in `field`: its field editor is the window's first responder.
    private static func requireFocused(
        _ field: NSTextField,
        _ name: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let editor = window.firstResponder as? NSTextView
        try s.check(
            editor != nil && editor === field.currentEditor(),
            "\(name) focused",
            got: "\(s.ui.focus(in: window)) focused"
        )
    }

    /// Find in files reads what git ignores (`.env`) and skips excluded folders (`node_modules`) and logs until
    /// Include excluded is ticked.
    private static func findInFilesIgnoredAndExcluded(
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        let mode = try s.ui.files(of: project)
        let ignoredHit = ".env:1 · TOKEN=secret"
        let excludedHit = "node_modules/left-pad/index.js:1 · module.exports = pad;"
        try await s.step("Press ⇧⌘F (Find in Files…) for an ignored file") {
            try s.user.press("F", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try requireFieldFocused(in: window, s: s)
        }

        try await s.step("Type “TOKEN” over the last query") {
            s.user.type("TOKEN", in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let names = (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? []).map(\.name)
            try ScenarioCheckFailure.requireEqual(names, [ignoredHit], "the matches: the ignored .env")
            _ = try s.ui.label("1 match in 1 file · 1 ignored", in: window)
            let box = try s.ui.checkbox("Include excluded", in: window, inside: panel)
            try s.check(!box.isOn, "Include excluded clear", got: "ticked")
        }
        await s.shot("find-in-files-ignored", of: window)

        try await s.step("Erase it and type “module.exports”") {
            s.user.type(String(repeating: "\u{7f}", count: "TOKEN".count) + "module.exports", in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            // Only in node_modules, an excluded folder: skipped without Include excluded.
            _ = try s.ui.label(SearchCounter.none, in: window, inside: panel)
            let names = (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? []).map(\.name)
            try s.check(names.isEmpty, "no matches", got: names.joined(separator: " | "))
        }

        try await s.step("Tick Include excluded") {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            try s.user.press(try s.ui.checkbox("Include excluded", in: window, inside: panel))
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            let names = (s.ui.drawnRows(inListLabeled: "Matches", in: window, inside: panel) ?? []).map(\.name)
            try ScenarioCheckFailure.requireEqual(names, [excludedHit], "the matches: the excluded module")
            _ = try s.ui.label("1 match in 1 file · 1 ignored", in: window)
        }
        await s.shot("find-in-files-excluded", of: window)

        try await s.step("Press Return (open in editor)") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(s.ui.findInFiles(in: window) == nil, "the panel closed", got: "still open")
            let module = "node_modules/left-pad/index.js"
            try ScenarioCheckFailure.requireEqual(mode.active?.path, module, "the open file")
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                Self.ignored[module],
                "the editor's text"
            )
        }
    }

    /// ⇧⌘O in a project with no files says what to type in place of the empty list.
    private static func openFileWithoutFiles(s: ScenarioContext) async throws {
        let blank = try await s.prepare("Make blank: a repository whose only commit removed its last file") {
            let blank = try await s.disk.makeGitRepository("blank")
            _ = try await s.disk.git(["rm", "-q", "README.md"], in: blank)
            _ = try await s.disk.git(["commit", "-q", "-m", "Remove the readme"], in: blank)
            return blank
        }
        let window = try await s.openProject(blank)
        let project = try s.ui.project(at: blank)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            try s.check(
                project.viewState.mode == .workspaces && project.viewState.isFilesPanelShown,
                "the Files panel",
                got: "\(project.viewState.mode)"
            )
            // The tree of an empty project is on screen before ⇧⌘O.
            try s.check(
                s.ui.views(in: window).contains { $0 is FilesSidebarView },
                "the Files tree on screen",
                got: s.ui.summary(of: window)
            )
        }

        try await s.step("Press ⇧⌘O (Open File…)") {
            try s.user.press("O", .command, in: window)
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

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.quickOpen(in: window) == nil, "the panel closed", got: "still open")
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

    /// The names of the tree's root, a folder's with its `/`.
    private struct RootEntries {
        /// Shown as they are.
        var visible: [String]
        /// Ignored by git, shown in the ignored colour.
        var ignored: [String]
        /// Shown, in the ignored colour, only with the eye pressed.
        var excluded: [String]
    }

    /// The names the tree's root should show: what is on disk without `.git`, `.DS_Store` and the empty folders.
    private static func rootEntries(of repo: URL, s: ScenarioContext) async throws -> RootEntries {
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
        let shown = names.filter { !excluded.contains($0) }
        return RootEntries(
            visible: shown.filter { !ignored.contains($0) },
            ignored: shown.filter { ignored.contains($0) },
            excluded: names.filter(excluded.contains)
        )
    }

    /// Fails unless the tree's rows `names` (`logs/`, `.env`) are drawn in the ignored colour.
    private static func requireIgnored(_ names: [String], in mode: FilesStore, s: ScenarioContext) throws {
        let rows = Dictionary(mode.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for name in names {
            let row = try s.found(rows[name], "the row \(name)")
            try s.check(row.showsIgnored, "\(name) in the ignored colour", got: "drawn as an ordinary row")
        }
    }
}
#endif
