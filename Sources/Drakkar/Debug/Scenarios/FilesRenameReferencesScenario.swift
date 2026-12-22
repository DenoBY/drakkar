#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Rename… of a file a language server knows about: the server's edits reach an open tab, which takes them back with
/// ⌘Z, and a closed file, and a notice counts them; with Update references off nothing but the name changes and nothing
/// is said; while the server thinks the popup says so, and Esc leaves the file as it was.
///
/// The server is the stand-in of ``LanguageServerScenario`` named `typescript-language-server`.
enum FilesRenameReferencesScenario {
    static let opened = "a.ts"
    static let closed = "z.ts"
    static let moved = "b.ts"
    static let box = "Update references"
    static let updated = "Updated 2 references in 2 files"

    static func importing(_ name: String) -> String {
        "import { b } from './\(name)';\n"
    }

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Files/FileNameRules.swift",
            "Sources/DrakkarUI/Files/FileNameDialog.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarUI/Review/BranchNameProblemLine.swift",
            "Sources/DrakkarUI/Notices/NoticePresenter+Outcomes.swift",
            "Sources/DrakkarState/Files/FileNameForm.swift",
            "Sources/DrakkarState/Files/FilesStore+Rename.swift",
            "Sources/DrakkarState/Files/FilesStore+RenameReferences.swift",
            "Sources/DrakkarState/Files/FileLanguageServers.swift",
            "Sources/DrakkarState/Files/FileLanguageServers+Rename.swift",
            "Sources/DrakkarServices/LSP/LanguageServer.swift",
        ),
        summary:
            "Rename… with a language server: imports follow in a tab, with ⌘Z, and in a closed file, a notice counts "
            + "them; \(box) off changes only the name; Esc while the server thinks leaves the file"
    ) { s in
        let repo = try await s.prepare(
            "Make shop with \(opened) and \(closed) importing \(moved), and a stand-in server"
        ) {
            try LanguageServerScenario.installServer(
                root: s.root.url,
                servers: ["typescript": "typescript-language-server"]
            )
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the shop",
                writing: [
                    opened: importing("b"), closed: importing("b"), moved: "export const b = 1;\n",
                ],
                in: repo
            )
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)
        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow(opened, in: window)
        }

        try await s.step("Click \(opened) in the tree") {
            try s.user.press(try s.ui.treeRow(opened, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(mode.active?.path, opened, "the open file")
            _ = try s.ui.serverQuestion(in: window)
        }

        try await s.step("Click Start") {
            try s.user.press(try s.ui.button("Start", in: window, inside: try s.ui.serverQuestion(in: window)))
        } expect: {
            let active = try s.found(mode.active, "the open file")
            guard case .ready = active.languageServer.status else {
                throw ScenarioCheckFailure(expected: "the server ready", actual: "\(active.languageServer.status)")
            }
        }

        try await openRename(of: moved, window: window, s: s)
        await s.shot("rename-popup", of: window)
        try await renameUpdatingReferences(repo: repo, window: window, project: project, s: s)

        try await s.step("Put the keyboard in \(opened) and press ⌘Z") {
            try s.user.focus(try s.ui.editorText(in: window))
            try s.user.press("z", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                importing("b"),
                "the tab's import taken back"
            )
        }

        try await s.step("Wait for the notice to go") {
        } expect: {
            try s.check(!tellsOfReferences(window: window, s: s), "no notice", got: "still there")
        }

        try await renameWithoutReferences(repo: repo, window: window, s: s)
        try await escapeWhileWaiting(repo: repo, window: window, s: s)
    }

    /// True while a notice on screen tells how a rename went for the references.
    private static func tellsOfReferences(window: NSWindow, s: ScenarioContext) -> Bool {
        s.ui.views(in: window).compactMap { $0 as? NoticeView }.contains { notice in
            UIProbe.subtree(notice).compactMap { ($0 as? NSTextField)?.stringValue }.contains {
                $0.hasPrefix("Updated ") || $0.hasPrefix("Renamed ")
            }
        }
    }

    /// Opens Rename… on `name`, whose popup says the server can update references.
    private static func openRename(of name: String, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Right-click \(name) in the tree") {
            let row = s.ui.treeRows(in: window).first { $0.accessibilityLabel()?.hasPrefix(name) == true }
            try s.user.rightClick(try s.found(row, "a tree row \(name)"))
        } expect: {
            _ = try s.ui.menuItem("Rename…", in: window)
        }

        try await s.step("Click Rename…") {
            try s.user.press(try s.ui.menuItem("Rename…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Rename file '\(name)'", in: window)
            try s.check(window.firstResponder is NSTextView, "the name field focused", got: s.ui.focus(in: window))
            let box = try s.ui.checkbox(box, in: window, inside: dialog)
            try s.check(box.isEnabled, "\(Self.box) on offer", got: "off")
        }
    }

    private static func renameUpdatingReferences(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        var seen = false
        try await s.step("Type c.ts and press Return") {
            s.user.type("c.ts\n", in: window)
        } expect: {
            if !seen { seen = (try? s.notice(updated, in: window)) != nil }
            try s.check(!s.disk.exists(repo.appending(path: moved)), "\(moved) gone from disk", got: "still there")
            _ = try s.disk.read("c.ts", in: repo)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                importing("c"),
                "the import in the open tab"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(closed, in: repo),
                importing("c"),
                "the import in the closed file"
            )
            try s.check(seen, "the notice “\(updated)”", got: s.ui.summary(of: window))
            try s.check(window.firstResponder is NSTableView, "the keyboard in the tree", got: s.ui.focus(in: window))
        }
    }

    /// With the box cleared, the keyboard and the selection staying in the field, only the name changes.
    private static func renameWithoutReferences(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await openRename(of: "c.ts", window: window, s: s)
        try await s.step("Clear \(box)") {
            let dialog = try s.ui.requireDialog("Rename file 'c.ts'", in: window)
            try s.user.press(try s.ui.checkbox(box, in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Rename file 'c.ts'", in: window)
            let box = try s.ui.checkbox(box, in: window, inside: dialog)
            try s.check(!box.isOn, "\(Self.box) cleared", got: "ticked")
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(
                field.selectedRange(),
                NSRange(location: 0, length: 4),
                "the name selected"
            )
        }

        try await s.step("Type d.ts and press Return") {
            s.user.type("d.ts\n", in: window)
        } expect: {
            try s.check(!s.disk.exists(repo.appending(path: "c.ts")), "c.ts gone from disk", got: "still there")
            let rows = s.ui.treeRowNames(in: window)
            try s.check(rows.contains { $0.hasPrefix("d.ts") }, "a tree row d.ts", got: "\(rows)")
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                importing("b"),
                "the import in the open tab"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(closed, in: repo),
                importing("c"),
                "the import in the closed file"
            )
            try s.check(!tellsOfReferences(window: window, s: s), "no notice", got: s.ui.summary(of: window))
        }
    }

    /// The stand-in waits on a name holding `slow`: the popup waits with the field read only, and Esc ends it.
    private static func escapeWhileWaiting(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await openRename(of: "d.ts", window: window, s: s)
        try await s.step("Tick \(box)") {
            let dialog = try s.ui.requireDialog("Rename file 'd.ts'", in: window)
            try s.user.press(try s.ui.checkbox(box, in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Rename file 'd.ts'", in: window)
            try s.check(try s.ui.checkbox(box, in: window, inside: dialog).isOn, "\(box) ticked", got: "cleared")
        }

        try await s.step("Type slow.ts and press Return") {
            s.user.type("slow.ts\n", in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Rename file 'd.ts'", in: window)
            _ = try s.ui.label("Updating references…", in: window, inside: dialog)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try s.check(!field.isEditable, "the field read only", got: "editable")
            let rename = try s.ui.button("Rename", in: window, inside: dialog)
            try s.check(!rename.isEnabled, "Rename off while waiting", got: "on")
        }
        await s.shot("updating-references", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.dialog("Rename file 'd.ts'", in: window) == nil, "the popup closed", got: "still open")
            _ = try s.disk.read("d.ts", in: repo)
            try s.check(!s.disk.exists(repo.appending(path: "slow.ts")), "no slow.ts on disk", got: "it is there")
            try s.check(window.firstResponder is NSTableView, "the keyboard in the tree", got: s.ui.focus(in: window))
        }
    }
}
#endif
