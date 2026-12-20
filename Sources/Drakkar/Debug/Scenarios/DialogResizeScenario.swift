#if DEBUG
import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Commit made bigger by dragging its corner, opened again at that size, then put back by a double click.
///
/// In a window that fills the screen, ⌘K opens Commit at its default size. A drag of the bottom right corner
/// grows it on both sides, still centred, and the size lands in `state.json` once the mouse is let go.
/// Cancel and ⌘K open it at that size again; a double click on its right edge brings back the default size
/// and forgets the kept one.
enum DialogResizeScenario {
    static let files = ["cart.txt", "receipt.txt"]
    /// How far the corner is dragged: right and down.
    static let drag = NSSize(width: 120, height: 90)

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarUI/Components/DialogResizing.swift",
            "Sources/DrakkarState/App/AppPanels.swift",
            "Sources/DrakkarUI/Git/CommitDialog.swift",
            "Sources/DrakkarServices/Persistence/AppState.swift",
            "Sources/Drakkar/Debug/Scenarios/DialogResizeScenario.swift",
        ),
        summary:
            "⌘K in a window that fills the screen: a drag of Commit's corner grows it on both sides, centred, "
            + "kept in state.json; Cancel and ⌘K open it at that size; a double click on its edge brings back "
            + "the default size and forgets the kept one"
    ) { s in
        let repo = try await s.prepare("Make shop with \(files.joined(separator: ", "))") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the files",
                writing: Dictionary(uniqueKeysWithValues: files.map { ($0, "\($0)\n") }),
                in: repo
            )
            return repo
        }
        let window = try await s.openProject(repo)
        try await s.useWholeScreen(window)
        try await s.prepare("claude edits the two files") {
            for file in files { try s.disk.write("\(file)\nedited\n", to: file, in: repo) }
        }

        var natural = NSSize.zero
        try await s.step("Press ⌘K (Commit…)") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            _ = try s.ui.button("Commit 2 files", in: window, inside: dialog)
            // 920 at Interface font size 13, scaled as the window is.
            try ScenarioCheckFailure.requireEqual(dialog.frame.width, Scale.length(920), "the width of Commit")
            natural = dialog.frame.size
        }
        await s.shot("commit-default", of: window)

        var enlarged = NSSize.zero
        try await s.step("Drag Commit's bottom right corner \(Int(drag.width)) right and \(Int(drag.height)) down") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let corner = dialog.convert(NSPoint(x: dialog.bounds.maxX - 1, y: dialog.bounds.maxY - 1), to: nil)
            try s.user.drag(at: corner, by: drag, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let host = try s.found(dialog.superview, "the dialog's layer")
            let expected = NSSize(
                width: min(natural.width + drag.width * 2, host.bounds.width - 64),
                height: min(natural.height + drag.height * 2, host.bounds.height - 64)
            )
            try ScenarioCheckFailure.requireEqual(dialog.frame.size, expected, "the size of Commit")
            try s.check(
                abs(dialog.frame.midX - host.bounds.midX) <= 1 && abs(dialog.frame.midY - host.bounds.midY) <= 1,
                "Commit centred",
                got: NSStringFromRect(dialog.frame)
            )
            let kept = DialogSize(width: Double(expected.width), height: Double(expected.height))
            try ScenarioCheckFailure.requireEqual(try await savedSize(s), kept, "the size in state.json")
            enlarged = expected
        }
        await s.shot("commit-enlarged", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
        }

        try await s.step("Press ⌘K again: Commit opens at the size it was dragged to") {
            try s.user.press("k", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try ScenarioCheckFailure.requireEqual(dialog.frame.size, enlarged, "the size of Commit")
        }

        try await s.step("Double-click Commit's right edge") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            let edge = dialog.convert(NSPoint(x: dialog.bounds.maxX + 2, y: dialog.bounds.midY), to: nil)
            try s.user.doubleClick(at: edge, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try ScenarioCheckFailure.requireEqual(dialog.frame.size, natural, "the size of Commit")
            try s.check(try await savedSize(s) == nil, "no size of Commit in state.json", got: "one kept")
        }
        await s.shot("commit-reset", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Commit to", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Commit to", in: window) == nil, "Commit closed", got: "still open")
        }
    }

    /// The size of Commit that `state.json` of the scenario's data folder holds.
    private static func savedSize(_ s: ScenarioContext) async throws -> DialogSize? {
        let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
        let state = try await FileAppStateStore(folder: support).load()
        return state?.panels.dialogs[DialogSizeKey.commit.rawValue]
    }
}
#endif
