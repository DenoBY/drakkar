#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Settings › Keymap: the keyboard button records a press, each press filters the list to the commands using
/// those keys, and Esc stops recording and keeps the filter.
enum KeymapSearchScenario {
    private static let button = "Find by shortcut"
    private static let press = "Press a shortcut…"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/SettingsKeymapPage.swift",
            "Sources/DrakkarUI/Settings/SettingsModel.swift",
            "Sources/Drakkar/Debug/Scenarios/KeymapSearchScenario.swift",
        ),
        summary: "Keymap: the keyboard button records a press that filters the list to the commands using those "
            + "keys; Esc keeps the filter, × and typing remove it, a row takes the recording over, closing the "
            + "window ends it"
    ) { s in
        let repo = try await s.prepare("Make the repository shop") { try await s.disk.makeRepository("shop") }
        let projectWindow = try await s.openProject(repo)

        var settings: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: projectWindow)
        } expect: {
            settings = try s.ui.settingsWindow()
        }
        let window = try s.found(settings, "the Settings window")
        s.ui.exposeSwiftUIAccessibility()

        try await s.step("Click Keymap in the list") {
            try s.user.press(try s.ui.accessibleButton("Keymap", in: window))
        } expect: {
            try s.ui.requireSettingsPage("Keymap", in: window)
        }

        try await s.step("Record a row: click Commit… and press ⇧⌘K, which Push… uses") {
            try s.user.press(try s.ui.accessibleButton("Commit…", in: window))
            s.user.postKey("k", [.command, .shift], in: window)
        } expect: {
            try requireRow("Commit…", saying: "⇧⌘K is used by Push…", in: window, s: s)
        }

        try await s.step("Press Esc: the row keeps its shortcut") {
            s.user.postKey("\u{1b}", [], in: window)
        } expect: {
            try requireRow("Commit…", keys: "⌘K", in: window, s: s)
        }

        try await s.step("Click the keyboard button") {
            try s.user.press(try s.ui.accessibleButton(button, in: window))
        } expect: {
            try requireText(press, in: window, s: s)
            try requireText("Esc cancel", in: window, s: s)
            try requireRow("Settings…", keys: "⌘,", in: window, s: s)
        }
        await s.shot("recording", of: window)

        try await s.step("Press ⌘K") {
            s.user.postKey("k", .command, in: window)
        } expect: {
            try requireText("⌘K", in: window, s: s)
            try requireText("Esc close", in: window, s: s)
            try requireRow("Commit…", keys: "⌘K", in: window, s: s)
            try requireNoRow("Push…", in: window, s: s)
            try requireNoRow("Settings…", in: window, s: s)
        }
        await s.shot("found", of: window)

        try await s.step("Press ⌘Y, which nothing uses: it replaces ⌘K") {
            s.user.postKey("y", .command, in: window)
        } expect: {
            try requireText("No command uses ⌘Y.", in: window, s: s)
            try requireNoRow("Commit…", in: window, s: s)
        }

        try await s.step("Press ⌘Z, a key of the menu") {
            s.user.postKey("z", .command, in: window)
        } expect: {
            try requireText("⌘Z is used by Undo and can’t be changed.", in: window, s: s)
        }

        try await s.step("Press Esc: recording stops, the filter stays") {
            s.user.postKey("\u{1b}", [], in: window)
        } expect: {
            try requireNoText("Esc close", in: window, s: s)
            _ = try s.ui.accessibleButton("Clear", in: window)
            try requireText("⌘Z is used by Undo and can’t be changed.", in: window, s: s)
        }
        await s.shot("kept", of: window)

        try await s.step("Press ⌃⌥⌘J after recording stopped: the filter does not change") {
            s.user.postKey("j", [.control, .option, .command], in: window)
            try await letPostedKeyArrive()
        } expect: {
            try requireText("⌘Z", in: window, s: s)
            try requireNoText("⌃⌥⌘J", in: window, s: s)
        }

        try await s.step("Type push: text takes over from the keys") {
            s.user.type("push", in: window)
        } expect: {
            try requireRow("Push…", keys: "⇧⌘K", in: window, s: s)
            try requireNoRow("Commit…", in: window, s: s)
            try requireNoText("⌘Z", in: window, s: s)
        }

        try await s.step("Click the keyboard button over the typed text") {
            try s.user.press(try s.ui.accessibleButton(button, in: window))
        } expect: {
            try requireText(press, in: window, s: s)
        }

        try await s.step("Press Esc before any shortcut: the text is back and still searches") {
            s.user.postKey("\u{1b}", [], in: window)
        } expect: {
            try requireNoText(press, in: window, s: s)
            try requireText("push", in: window, s: s)
            try requireRow("Push…", keys: "⇧⌘K", in: window, s: s)
            try requireNoRow("Commit…", in: window, s: s)
        }

        try await s.step("Click the keyboard button again") {
            try s.user.press(try s.ui.accessibleButton(button, in: window))
        } expect: {
            try requireText(press, in: window, s: s)
        }

        try await s.step("Press ⌘K: the keys take over from the text") {
            s.user.postKey("k", .command, in: window)
        } expect: {
            try requireText("Esc close", in: window, s: s)
            try requireNoText("push", in: window, s: s)
            try requireRow("Commit…", keys: "⌘K", in: window, s: s)
            try requireNoRow("Push…", in: window, s: s)
        }

        try await s.step("Click the row Commit… while recording: the row takes the recording over") {
            try s.user.press(try s.ui.accessibleButton("Commit…", in: window))
        } expect: {
            try requireRow("Commit…", saying: "Press new shortcut…", in: window, s: s)
            try requireNoText("Esc close", in: window, s: s)
            try requireText("⌘K", in: window, s: s)
        }

        try await s.step("Press Esc: the row is back, still filtered") {
            s.user.postKey("\u{1b}", [], in: window)
        } expect: {
            try requireRow("Commit…", keys: "⌘K", in: window, s: s)
            try requireNoRow("Push…", in: window, s: s)
        }

        try await s.step("Click ×: the whole list is back") {
            try s.user.press(try s.ui.accessibleButton("Clear", in: window))
        } expect: {
            try requireRow("Settings…", keys: "⌘,", in: window, s: s)
            try requireRow("Push…", keys: "⇧⌘K", in: window, s: s)
        }

        try await s.step("Click the keyboard button and close the window") {
            try s.user.press(try s.ui.accessibleButton(button, in: window))
            try s.user.press("W", .command, in: window)
        } expect: {
            try s.check(!window.isVisible, "the Settings window closed", got: "still open")
        }

        try await s.step("Press ⌘, again: nothing is recording") {
            try s.user.press(",", .command, in: projectWindow)
        } expect: {
            let again = try s.ui.settingsWindow()
            try s.ui.requireSettingsPage("Keymap", in: again)
            try requireNoText(press, in: again, s: s)
        }
    }

    /// Waits for a posted press that changes nothing, so that the check after it does not run before it.
    private static func letPostedKeyArrive() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Requires the row of `command` to show exactly `keys`: a taken shortcut's message has the keys in it too.
    private static func requireRow(
        _ command: String,
        keys: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let row = try s.ui.accessibleButton(command, in: window)
        try ScenarioCheckFailure.requireEqual(row.name, "\(command), \(keys)", "the \(command) row")
    }

    /// Requires the row of `command` to read `text` among its texts, which SwiftUI joins in the button's name.
    private static func requireRow(
        _ command: String,
        saying text: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let row = try s.ui.accessibleButton(command, in: window)
        try s.check(row.name.contains(text), "the \(command) row saying \(text)", got: row.name)
    }

    private static func requireNoRow(
        _ command: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        try s.check(s.ui.accessibleButtons(command, in: window).isEmpty, "no \(command) row", got: "there is one")
    }

    private static func requireText(
        _ text: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        try s.check(s.ui.showsText(text, in: window), "the text \(text)", got: s.ui.accessibilityDump(of: window))
    }

    private static func requireNoText(
        _ text: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        try s.check(!s.ui.showsText(text, in: window), "no text \(text)", got: "it is shown")
    }
}
#endif
