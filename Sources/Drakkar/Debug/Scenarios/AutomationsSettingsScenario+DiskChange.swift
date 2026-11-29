#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

extension AutomationsSettingsScenario {
    static let changedOnDisk = "This file changed on disk"
    static let goneFromDisk = "This file was deleted or moved"

    /// A file of the automation typed in while another program changes it.
    ///
    /// The editor's save, by ⌘S or as it gives up the keys, writes nothing, and the yellow bar of Files shows over it
    /// without Show difference; Keep mine writes the typed text, Take the disk version shows the file on disk. Deleted under
    /// the typed text, the file stays open with the bar, and Keep mine brings it back.
    static func fileChangedOnDisk(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let file = folder.appending(path: newFile)
        try await s.step("Click \(newFile) in the tree") {
            try s.user.press(try s.ui.accessibleButton(newFile, in: settings))
        } expect: {
            try s.requireRow(newFile, isLit: true, in: settings)
            _ = try s.ui.editorText(in: settings)
        }
        try await typeIntoEditor("Mine. ", s: s, settings: settings)

        try await s.step("Another program writes \(newFile)", within: .seconds(30)) {
            try "Theirs.\n".write(to: file, atomically: true, encoding: .utf8)
        } expect: {
            _ = try s.ui.accessibleButton("Allow", in: settings)
            let editor = try s.ui.editorText(in: settings)
            try s.check(editor.string.contains("Mine. "), "the typed text in the editor", got: editor.string)
            try requireNoBar(in: settings, s: s)
        }

        try await s.step("Press ⌘S", within: .seconds(30)) {
            try s.user.press("s", .command, in: settings)
        } expect: {
            try s.check(
                barMessage(in: settings, s: s) != nil,
                "the yellow bar over the editor",
                got: s.ui.summary(of: settings)
            )
            let editor = try s.ui.editorText(in: settings)
            try s.check(settings.firstResponder === editor, "the keys still in the editor", got: "elsewhere")
        }
        try await s.step("Look at the bar and the notices") {
        } expect: {
            try requireBar(changedOnDisk, buttons: ["Take the disk version", "Keep mine"], in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(newFile, in: folder),
                "Theirs.\n",
                "\(newFile) on disk"
            )
            // Each version told joins one notice of the automation as ×N.
            let changes = s.app.store.noticeCenter.stacks.values.joined().filter { notice in
                if case .automation(.changed) = notice.content { true } else { false }
            }
            try s.check(changes.count <= 1, "one notice of the automation's changes", got: "\(changes.count)")
        }
        await s.shot("file-changed-on-disk", of: settings)

        var mine = ""
        try await s.step("Click Keep mine", within: .seconds(30)) {
            mine = try s.ui.editorText(in: settings).string
            try s.user.press(try s.ui.button("Keep mine", in: settings))
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(newFile, in: folder), mine, "\(newFile) on disk")
            try requireNoBar(in: settings, s: s)
        }

        try await typeIntoEditor("More. ", s: s, settings: settings)
        try await s.step("Another program writes \(newFile) again", within: .seconds(30)) {
            try "Theirs again.\n".write(to: file, atomically: true, encoding: .utf8)
        } expect: {
            let entry = s.app.store.automations.entry(slug: slug)
            let read = try s.disk.read(newFile, in: folder)
            try s.check(entry?.allowRequest != nil && read == "Theirs again.\n", "the change seen", got: read)
        }
        try await clickRowToSave(s: s, settings: settings)
        try await s.step("Click Take the disk version") {
            try requireBar(changedOnDisk, buttons: ["Take the disk version", "Keep mine"], in: settings, s: s)
            try s.user.press(try s.ui.button("Take the disk version", in: settings))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: settings).string,
                "Theirs again.\n",
                "the editor"
            )
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(newFile, in: folder),
                "Theirs again.\n",
                "\(newFile) on disk"
            )
            try requireNoBar(in: settings, s: s)
        }

        try await typeIntoEditor("Kept. ", s: s, settings: settings)
        try await s.step("Another program deletes \(newFile)", within: .seconds(30)) {
            try FileManager.default.removeItem(at: file)
        } expect: {
            try requireBar(goneFromDisk, buttons: ["Keep mine", "Close tab"], in: settings, s: s)
            let editor = try s.ui.editorText(in: settings)
            try s.check(editor.string.contains("Kept. "), "the typed text in the editor", got: editor.string)
        }
        await s.shot("file-deleted-on-disk", of: settings)

        try await s.step("Click Keep mine", within: .seconds(30)) {
            mine = try s.ui.editorText(in: settings).string
            try s.user.press(try s.ui.button("Keep mine", in: settings))
        } expect: {
            try s.check(s.disk.exists(file), "\(newFile) back on disk", got: "gone")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(newFile, in: folder), mine, "\(newFile) on disk")
            try requireNoBar(in: settings, s: s)
            try s.requireRow(newFile, isLit: true, in: settings)
        }

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
        }
    }

    private static func typeIntoEditor(_ text: String, s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click into the editor and type “\(text)”") {
            let editor = try s.ui.editorText(in: settings)
            settings.makeFirstResponder(editor)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            s.user.type(text, in: settings)
        } expect: {
            let editor = try s.ui.editorText(in: settings)
            try s.check(editor.string.hasPrefix(text), "“\(text)” in the editor", got: editor.string)
        }
    }

    /// A click on the lit row of the file ends typing: the editor saves as it gives up the keys.
    private static func clickRowToSave(s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(newFile) in the tree", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton(newFile, in: settings))
        } expect: {
            try s.requireRow(newFile, isLit: true, in: settings)
            try s.check(
                barMessage(in: settings, s: s) != nil,
                "the yellow bar over the editor",
                got: s.ui.summary(of: settings)
            )
        }
    }

    /// The text of the bar's message on screen, `nil` without the bar.
    private static func barMessage(in settings: NSWindow, s: ScenarioContext) -> String? {
        s.ui.views(in: settings).compactMap { $0 as? NSTextField }.first { label in
            !label.isHiddenOrHasHiddenAncestor
                && (label.stringValue.hasPrefix(changedOnDisk) || label.stringValue.hasPrefix(goneFromDisk))
        }?.stringValue
    }

    private static func requireBar(
        _ message: String,
        buttons: [String],
        in settings: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let shown = try s.found(barMessage(in: settings, s: s), "the yellow bar", got: s.ui.summary(of: settings))
        try s.check(shown.hasPrefix(message), "“\(message)…”", got: shown)
        for title in buttons {
            let button = try s.ui.button(title, in: settings)
            try s.check(!button.isHiddenOrHasHiddenAncestor, "\(title) in the bar", got: "hidden")
        }
        let difference = s.ui.views(in: settings).compactMap { $0 as? ChromeButton }.filter {
            $0.title == "Show difference" && !$0.isHiddenOrHasHiddenAncestor
        }
        try s.check(difference.isEmpty, "no Show difference", got: "there")
    }

    private static func requireNoBar(in settings: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) {
        let shown = barMessage(in: settings, s: s)
        try s.check(shown == nil, "no yellow bar", got: shown ?? "")
    }
}
#endif
