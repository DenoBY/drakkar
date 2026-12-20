#if DEBUG
import AppKit
import DrakkarModel
import DrakkarState
import Foundation

extension WorkspaceSettingsScenario {
    /// Checks the card when `.drakkar/workspace/workspace.json` comes in while Setup has an edit.
    ///
    /// The yellow warning over the card says the file sets the fields now, Done is off and Ask is gone, the edit stays
    /// in view; Reload shows the file, read-only, with Close. The file gone again, the settings are Drakkar's as before.
    static func fileTakesOver(project: ProjectStore, repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        let warning = "\(WorkspaceConfig.relativePath) changed while you edited; it sets these fields now."
        let fileSetup = "composer install"
        let typed = "make mine"
        try await openSheet(in: window, s: s)
        try await s.step("Look at the Setup field") {
        } expect: {
            _ = try setupEditor(in: window, s: s)
            try s.check(!s.ui.showsText(warning, in: window), "no warning", got: "shown")
        }
        try await s.step("Click the Setup field") {
            try s.user.focus(try setupEditor(in: window, s: s))
        } expect: {
            let editor = try setupEditor(in: window, s: s)
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }
        try await s.step("Type \(typed)") {
            s.user.type(typed, in: window)
        } expect: {
            let text = try setupEditor(in: window, s: s).string
            try s.check(text.contains(typed), "\(typed) in the Setup field", got: text)
        }

        try await s.prepare("A pull brings \(WorkspaceConfig.relativePath) with a setup of its own") {
            let data = try JSONSerialization.data(
                withJSONObject: ["setup": fileSetup, "copy": ["vendor/"]],
                options: [.sortedKeys]
            )
            try s.disk.write(
                try s.found(String(bytes: data, encoding: .utf8), "the settings as text"),
                to: WorkspaceConfig.relativePath,
                in: repo
            )
        }
        try await s.step("Look at the card") {
        } expect: {
            try requireSheet(warning, in: window, s: s)
            let done = try s.ui.accessibleButton("Done", in: window)
            try s.check(!done.isEnabled, "Done off", got: "on")
            _ = try s.ui.accessibleButton("Reload", in: window)
            _ = try s.ui.accessibleButton("Cancel", in: window)
            let asks = s.ui.accessibleElements(in: window).filter(isAskClaude)
            try s.check(asks.isEmpty, "no Ask claude", got: asks.map(\.name).joined(separator: " | "))
            // The fields can't change now: the edit stays in view as text.
            let shown = s.ui.accessibleElements(in: window).map(\.name).filter { $0.contains(typed) }
            try s.check(!shown.isEmpty, "the edit still in view", got: "gone")
        }
        await s.shot("file-took-over", of: window)

        try await s.step("Click Reload") {
            try s.user.press(try s.ui.accessibleButton("Reload", in: window))
        } expect: {
            // Its line says what git sees of the folder, which the scripts kept out of git decide.
            try s.check(
                s.ui.showsText(startingWith: "In \(WorkspaceConfig.relativePath)", in: window),
                "the settings in the file",
                got: s.ui.buttonSummary(in: window)
            )
            try s.check(!s.ui.showsText(warning, in: window), "the warning gone", got: "still there")
            try s.check(s.ui.showsText(fileSetup, in: window), "the file's setup shown", got: "none")
            let edits = s.ui.accessibleElements(in: window).map(\.name).filter { $0.contains(typed) }
            try s.check(edits.isEmpty, "the edit gone", got: edits.joined(separator: " | "))
            _ = try s.ui.accessibleButton("Close", in: window)
        }

        try await s.step("Click Close") {
            try s.user.press(try s.ui.accessibleButton("Close", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Workspace settings", in: window), "the sheet closed", got: "open")
            try s.check(project.settings.snapshot().source == .repoFile, "the settings from the file", got: "Drakkar's")
        }

        try await s.prepare("The pull is undone: \(WorkspaceConfig.relativePath) goes") {
            try FileManager.default.removeItem(at: repo.appending(path: WorkspaceConfig.relativePath))
        }
        try await s.step("Look at the settings") {
        } expect: {
            let shown = project.settings.snapshot()
            try s.check(shown.source == .drakkar, "Drakkar's settings again", got: "the file's")
            try s.check(shown.setup != fileSetup, "not the file's setup", got: shown.setup ?? "none")
        }
    }

    /// True for the sheet's `Ask ✻ claude to set up…` button, which reads `Ask claude to set up…`: the right rail's
    /// Ask button reads `Ask` alone.
    static func isAskClaude(_ element: AccessibleElement) -> Bool {
        element.role == .button && element.name.hasPrefix("Ask ") && element.name.contains(" to set up")
    }
}
#endif
