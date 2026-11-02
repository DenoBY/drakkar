import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The keys of a search's options: in the find bar and in Find in files ⌥C, ⌥W and ⌥X flip Match case, Whole
/// words and Regex and search again without typing into the field; the toggles' tooltips and Settings › Keymap
/// name the keys, and a key changed in the keymap takes over.
enum FindToggleKeysScenario {
    static let file = "notes.txt"
    /// `t.p` finds four as plain text, two with Match case, three as whole words and five as a regex.
    static let text = "T.p T.p t.p t.ps top\n"
    static let query = "t.p"
    static let plain = 4
    struct Option {
        let name: String
        let key: String
        let tip: String
        let matches: Int
    }
    static let options = [
        Option(name: "Match case", key: "c", tip: "Match case (⌥C)", matches: 2),
        Option(name: "Whole words", key: "w", tip: "Whole words (⌥W)", matches: 3),
        Option(name: "Regex", key: "x", tip: "Regex: the query is a regular expression (⌥X)", matches: 5),
    ]
    /// The key the scenario gives Match case in the keymap.
    static let movedKeys = "⌃⌘I"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/FindBar.swift",
            "Sources/DrakkarUI/Files/FindInFilesPanel.swift",
            "Sources/DrakkarUI/Files/FindQueryField.swift",
            "Sources/DrakkarUI/Files/FilesControls.swift",
        ),
        summary: "⌥C, ⌥W and ⌥X flip the find options in both searches; tooltips and Keymap name them"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: text], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)

        try await s.step("Press ⌘5 (Files)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            _ = try s.ui.treeRow(file, in: window)
        }

        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.ui.editorText(in: window).string, text, "the editor's text")
        }

        try await s.step("Put the keyboard in the editor") {
            try s.user.focus(try s.ui.editorText(in: window))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the editor focused", got: s.ui.focus(in: window))
        }

        try await s.step("Press ⌘F") {
            try s.user.press("f", .command, in: window)
        } expect: {
            _ = try findBar(in: window, s: s)
        }

        try await s.step("Type “\(query)” into the find bar") {
            s.user.type(query, in: window)
        } expect: {
            let bar = try findBar(in: window, s: s)
            try requireCount(plain, in: bar, s: s)
            try requireTips(in: bar, s: s)
        }
        await s.shot("find-bar", of: window)

        for option in options {
            try await s.step("Press ⌥\(option.key.uppercased()) in the find bar: \(option.name) on") {
                s.user.pressInFocus(option.key, .option, in: window)
            } expect: {
                let bar = try findBar(in: window, s: s)
                try requireCount(option.matches, in: bar, s: s)
                try requireQueryKept(in: bar, s: s)
            }
            try await s.step("Press ⌥\(option.key.uppercased()) in the find bar: \(option.name) off") {
                s.user.pressInFocus(option.key, .option, in: window)
            } expect: {
                let bar = try findBar(in: window, s: s)
                try requireCount(plain, in: bar, s: s)
                try requireQueryKept(in: bar, s: s)
            }
        }

        try await s.step("Press ⇧⌘F (Find in Files…)") {
            try s.user.press("F", .command, in: window)
        } expect: {
            _ = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
        }

        try await s.step("Type “\(query)” into Find in files") {
            s.user.type(query, in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            _ = try s.ui.label(summary(plain), in: window, inside: panel)
            try requireTips(in: panel, s: s)
        }
        await s.shot("find-in-files", of: window)

        for option in options {
            try await s.step("Press ⌥\(option.key.uppercased()) in Find in files: \(option.name) on") {
                s.user.pressInFocus(option.key, .option, in: window)
            } expect: {
                let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
                _ = try s.ui.label(summary(option.matches), in: window, inside: panel)
                try requireQueryKept(in: panel, s: s)
            }
            try await s.step("Press ⌥\(option.key.uppercased()) in Find in files: \(option.name) off") {
                s.user.pressInFocus(option.key, .option, in: window)
            } expect: {
                let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
                _ = try s.ui.label(summary(plain), in: window, inside: panel)
                try requireQueryKept(in: panel, s: s)
            }
        }

        try await s.prepare("Give Match case \(movedKeys) in the keymap") {
            var settings = s.app.store.settings
            settings.keymap["findMatchCase"] = movedKeys
            await s.app.store.saveSettings(settings)
        }

        try await s.step("Look at Match case's tooltip") {
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            _ = try tip("Match case (\(movedKeys))", in: panel, s: s)
        }

        try await s.step("Press \(movedKeys) in Find in files") {
            try s.user.press("i", [.control, .command], in: window)
        } expect: {
            let panel = try s.found(s.ui.findInFiles(in: window), "the Find in files panel")
            _ = try s.ui.label(summary(2), in: window, inside: panel)
            try requireQueryKept(in: panel, s: s)
        }

        var settings: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            settings = try s.ui.settingsWindow()
        }
        let settingsWindow = try s.found(settings, "the Settings window")
        s.ui.exposeSwiftUIAccessibility()

        try await s.step("Click Keymap in the list") {
            try s.user.press(try s.ui.accessibleButton("Keymap", in: settingsWindow))
        } expect: {
            try s.ui.requireSettingsPage("Keymap", in: settingsWindow)
            for (name, keys) in [("Match case", movedKeys), ("Whole words", "⌥W"), ("Regex", "⌥X")] {
                let row = try s.ui.accessibleButton(name, in: settingsWindow).name
                try s.check(row.contains(keys), "the row \(name) naming \(keys)", got: row)
            }
        }
        await s.shot("keymap", of: settingsWindow)
    }

    private static func summary(_ matches: Int) -> String {
        SearchCounter.summary(matches: matches, files: 1, isTruncated: false, ignoredFiles: 0)
    }

    private static func findBar(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(s.ui.views(in: window).first { $0 is FindBar }, "the find bar")
    }

    /// The find bar's counter reads `n of total`, whichever match is current.
    private static func requireCount(_ total: Int, in bar: NSView, s: ScenarioContext) throws {
        let texts = UIProbe.subtree(bar).compactMap { ($0 as? NSTextField)?.stringValue }
        try s.check(
            texts.contains { $0.hasSuffix(" of \(total)") },
            "the counter at \(total) matches",
            got: texts.joined(separator: " | ")
        )
    }

    /// The press flipped an option and typed nothing: the field still reads the query.
    private static func requireQueryKept(in container: NSView, s: ScenarioContext) throws {
        let texts = UIProbe.subtree(container).compactMap { ($0 as? NSTextField)?.stringValue }
        try s.check(texts.contains(query), "the field reading “\(query)”", got: texts.joined(separator: " | "))
    }

    private static func requireTips(in container: NSView, s: ScenarioContext) throws {
        for option in options {
            _ = try tip(option.tip, in: container, s: s)
        }
    }

    private static func tip(_ text: String, in container: NSView, s: ScenarioContext) throws -> NSView {
        try s.found(UIProbe.subtree(container).first { $0.toolTip == text }, "a toggle with the tooltip “\(text)”")
    }
}
