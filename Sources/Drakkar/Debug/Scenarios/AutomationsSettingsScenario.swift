import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Settings › Automations on the real background program with the fake agent: + Add, a name that can't be saved and
/// one that can, the tick, Run now with its live output and Stop all, a finished run in Runs, a taken file name in a
/// tab, a field of General; a file changed from outside waits for Allow with its tick inactive; the prompt in Split,
/// Preview and Editor; a long prompt of wrapped lines keeps still as it scrolls; the mode; Delete and its Undo.
///
/// The launch's data folder is not the user's, so nothing reaches launchd: the program is started by hand.
enum AutomationsSettingsScenario {
    static let untitled = "Untitled"
    static let name = "Morning logs"
    static let slug = "untitled"
    static let emptyName = "Couldn’t save: the name is empty"
    static let takenFile = "the automation already has PROMPT.md"
    static let newFile = "notes.md"
    static let waits = "waits for Allow"
    static let changedTitle = "Changed from outside"
    static let changedPrompt = "# \(changedTitle)\n\nRead the logs.\n"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/AutomationsPage.swift",
            "Sources/DrakkarUI/Settings/AutomationsPageState.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationsPage.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationsActions.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationTree.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationPane.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationGeneral.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationFiles.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowEditor.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowPreview.swift",
            "Sources/Drakkar/Debug/Scenarios/SettingsEditorProbes.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationTools.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationRuns.swift",
            "Sources/DrakkarUI/Settings/SettingsWindowController.swift",
            "Sources/DrakkarUI/Settings/SettingsModel.swift",
            "Sources/DrakkarUI/Settings/SettingsPages.swift",
            "Sources/DrakkarUI/App/AppChrome.swift",
            "Sources/DrakkarState/Automations/AutomationsStore.swift",
            "Sources/DrakkarServices/Automations/",
            "Sources/DrakkarServices/Claude/Headless/",
        ),
        summary: "Settings › Automations: + Add, rename in place, the tick, Run now with the fake agent, Runs, a file "
            + "changed from outside waits for Allow with the tick inactive, the prompt in Split, Preview and Editor, "
            + "a long wrapped prompt keeps still as it scrolls, the mode, Delete and Undo"
    ) { s in
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        let folder = support.appending(path: "automations/\(slug)", directoryHint: .isDirectory)
        let automations = s.app.store.automations
        try await s.prepare("The fake agent is the agent of the runs, and it hangs until it is stopped") {
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"]
            await s.app.store.saveSettings(settings)
            setenv("FAKE_CLAUDE_HANG", "1", 1)
        }
        let settings = try await openPage(s)

        try await s.step("Click Add") {
            try s.user.press(try s.ui.accessibleButton("Add", in: settings))
        } expect: {
            try s.check(s.disk.exists(folder.appending(path: Automation.fileName)), "its folder", got: "no folder")
            try s.check(s.disk.exists(folder.appending(path: "PROMPT.md")), "its prompt", got: "no prompt")
            let entry = try row(of: automations, s: s)
            try s.check(entry.tick == .off, "no tick", got: "\(entry.tick)")
            try s.check(entry.isRunnable, "allowed at once", got: "\(entry.status)")
            _ = try s.ui.accessibleButton(untitled, in: settings)
            _ = try s.ui.accessibleButton("PROMPT.md", in: settings)
        }
        await s.shot("new", of: settings)

        try await rename(s, settings: settings, folder: folder)

        try await s.step("Click the tick of \(name)") {
            try s.user.press(try tick(in: settings, s: s))
        } expect: {
            let entry = try row(of: automations, s: s)
            try s.check(entry.tick == .on, "the tick on", got: "\(entry.tick)")
            try ScenarioCheckFailure.requireEqual(try tick(in: settings, s: s).value, "on", "the tick")
        }

        try await runAndStop(s, settings: settings)
        try await runToTheEnd(s, settings: settings)
        try await nameFile(s, settings: settings, folder: folder)

        try await s.step("Click the When field") {
            try s.user.press(try s.ui.accessibleButton("When", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Every day at", in: settings)
        }

        try await s.step("Choose Every day at") {
            try s.user.press(try s.ui.accessibleButton("Every day at", in: settings))
        } expect: {
            let entry = try row(of: automations, s: s)
            guard case .daily = entry.automation?.schedule else {
                throw ScenarioCheckFailure(
                    expected: "a daily schedule",
                    actual: "\(String(describing: entry.automation))"
                )
            }
            try s.check(entry.isRunnable, "still allowed: the form changed it", got: "\(entry.status)")
        }
        await s.shot("general", of: settings)

        try await waitForAllow(s, settings: settings, folder: folder)
        try await previewPrompt(s, settings: settings)
        try await scrollLongPrompt(s, settings: settings, folder: folder)
        try await changeMode(s, settings: settings)
        try await deleteAndUndo(s, settings: settings, folder: folder)
    }

    private static func row(of automations: AutomationsStore, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> AutomationEntry
    {
        try s.found(automations.entry(slug: slug), "the automation’s row")
    }

    /// The tick of the only row with one: VoiceOver reads a checkbox, not a button.
    private static func tick(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> AccessibleElement
    {
        try s.found(s.ui.accessibleElements(in: window).first { $0.name == "On" }, "the tick")
    }

    private static func openPage(_ s: ScenarioContext) async throws -> NSWindow {
        var start: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            start = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let welcome = try s.found(start, "the Welcome window")
        s.ui.exposeSwiftUIAccessibility()
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: welcome)
        } expect: {
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Automations") {
            try s.user.press(try s.ui.accessibleButton("Automations", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Run automations", in: settings)
            try s.check(s.ui.showsText("No automations yet", in: settings), "the empty page", got: "not there")
            _ = try s.ui.accessibleButton("Add", in: settings)
            try s.check(
                s.ui.showsText("Morning logs", in: settings) == false,
                "no examples on the empty page",
                got: "an example"
            )
        }
        await s.shot("empty", of: settings)
        return settings
    }

    private static func textField(
        showing text: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> NSTextField {
        let fields = s.ui.views(in: window).compactMap { $0 as? NSTextField }
        return try s.found(fields.first { $0.isEditable && $0.stringValue == text }, "the field showing “\(text)”")
    }

    /// An empty name stays open with the reason, a good one goes to `automation.json`, and the folder stays.
    private static func rename(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        try await s.step("Click the name") {
            try s.user.focus(try textField(showing: untitled, in: settings, s: s))
        } expect: {
            let field = try textField(showing: untitled, in: settings, s: s)
            try s.check(field.currentEditor() != nil, "the name focused", got: s.ui.focus(in: settings))
        }

        var field: NSTextField?
        try await s.step("Select the name and press ⌫") {
            let shown = try textField(showing: untitled, in: settings, s: s)
            let editor = try s.found(shown.currentEditor() as? NSTextView, "the field’s editor")
            editor.selectAll(nil)
            s.user.type("\u{7f}", in: settings)
            field = shown
        } expect: {
            try ScenarioCheckFailure.requireEqual(field?.currentEditor()?.string, "", "the name typed")
        }

        try await s.step("Press ↵") {
            s.user.type("\n", in: settings)
        } expect: {
            try s.check(s.ui.showsText(emptyName, in: settings), "“\(emptyName)”", got: "no reason")
        }
        await s.shot("rename-empty", of: settings)

        try await s.step("Type \(name) and press ↵") {
            s.user.type(name + "\n", in: settings)
        } expect: {
            let data = try? Data(contentsOf: folder.appending(path: Automation.fileName))
            let saved = data.flatMap { try? Automation.parse($0) }
            try ScenarioCheckFailure.requireEqual(saved?.name, name, "the name in \(Automation.fileName)")
            try s.check(!s.ui.showsText(emptyName, in: settings), "the reason gone", got: "still there")
            _ = try s.ui.accessibleButton(name, in: settings)
        }
    }

    /// Run now with the agent hanging: Stop, `1 running`, the live output, and `Stop all` ends it.
    private static func runAndStop(_ s: ScenarioContext, settings: NSWindow) async throws {
        let automations = s.app.store.automations
        try await s.step("Click Run now", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Run now", in: settings))
        } expect: {
            try s.check(automations.running.count == 1, "a run under way", got: "\(automations.running.count)")
            _ = try s.ui.accessibleButton("Stop", in: settings)
            _ = try s.ui.button("1 running", in: settings)
            _ = try s.ui.button("Stop all", in: settings)
        }

        try await s.step("Click 1 running") {
            try s.user.press(try s.ui.button("1 running", in: settings))
        } expect: {
            let tab = try s.ui.accessibleButton("Runs", in: settings)
            try s.check(tab.isSelected, "the section Runs", got: "another section")
            try s.check(s.ui.showsText("running", in: settings), "the run’s row", got: "not there")
            try s.check(s.ui.showsText("read only", in: settings), "the live output", got: "not there")
            try s.check(
                s.ui.accessibleElements(in: settings).contains { $0.name.contains("Fake claude: done.") },
                "what the agent said, readable",
                got: "not there"
            )
        }
        await s.shot("running", of: settings)

        try await s.step("Click Stop all", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Stop all", in: settings))
        } expect: {
            try s.check(automations.running.isEmpty, "nothing under way", got: "\(automations.running.count)")
            _ = try s.ui.accessibleButton("Run now", in: settings)
            try s.check(
                s.ui.accessibleElements(in: settings).contains { $0.role == .button && $0.name.contains("stopped") },
                "the stopped run in the list",
                got: s.ui.buttonSummary(in: settings)
            )
            try s.check((try? s.ui.button("Stop all", in: settings)) == nil, "no Stop all left", got: "still there")
        }
    }

    /// Run now with the agent answering: the run ends, its record opens.
    private static func runToTheEnd(_ s: ScenarioContext, settings: NSWindow) async throws {
        let automations = s.app.store.automations
        unsetenv("FAKE_CLAUDE_HANG")
        try await s.step("Click Run now", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Run now", in: settings))
        } expect: {
            let id = try s.found(automations.entry(slug: slug)?.automation?.id, "its id")
            let runs = await automations.runs(of: id)
            try ScenarioCheckFailure.requireEqual(runs.first?.status, .done, "the last run’s status")
            try s.check(
                s.ui.accessibleElements(in: settings).contains { $0.role == .button && $0.name.contains("done") },
                "the run in the list",
                got: s.ui.buttonSummary(in: settings)
            )
        }
        await s.shot("runs", of: settings)

        try await s.step("Click the finished run") {
            let row = s.ui.accessibleElements(in: settings).first {
                $0.role == .button && $0.name.contains("done")
            }
            try s.user.press(try s.found(row, "the run’s row"))
        } expect: {
            _ = try s.ui.accessibleButton("‹ Runs", in: settings)
            try s.check(s.ui.showsText("Fake claude: done.", in: settings), "the result", got: "no result")
        }
        await s.shot("run-open", of: settings)

        // The page list has a General too; the section's comes after it.
        try await s.step("Click General") {
            try s.user.press(try s.found(s.ui.accessibleButtons("General", in: settings).last, "the section General"))
        } expect: {
            _ = try s.ui.accessibleButton("Project", in: settings)
            _ = try s.ui.accessibleButton("PROMPT.md", in: settings)
        }
    }

    /// `+` of the tabs: a taken name stays with the reason, a free one is a file that needs no new Allow.
    private static func nameFile(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        try await s.step("Click + in the tabs") {
            try s.user.press(try s.ui.accessibleButton("Add a file", in: settings))
        } expect: {
            try s.check(s.ui.showsText("↵ create · Esc cancel", in: settings), "the key hint", got: "no hint")
        }

        try await s.step("Click the name") {
            let fields = s.ui.views(in: settings).compactMap { $0 as? NSTextField }
            let field = fields.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "name.md" }
            try s.user.focus(try s.found(field, "the field of the name"))
        } expect: {
            let fields = s.ui.views(in: settings).compactMap { $0 as? NSTextField }
            let field = fields.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "name.md" }
            try s.check(field?.currentEditor() != nil, "the name focused", got: s.ui.focus(in: settings))
        }

        try await s.step("Type PROMPT.md and press ↵") {
            s.user.type("PROMPT.md\n", in: settings)
        } expect: {
            try s.check(s.ui.showsText(takenFile, in: settings), "“\(takenFile)”", got: "no reason")
        }
        await s.shot("file-taken", of: settings)

        try await s.step("Type \(newFile) and press ↵") {
            s.user.type(newFile + "\n", in: settings)
        } expect: {
            try s.check(s.disk.exists(folder.appending(path: newFile)), "\(newFile) on disk", got: "no file")
            try s.check(!s.ui.showsText(takenFile, in: settings), "the reason gone", got: "still there")
            let entry = try row(of: s.app.store.automations, s: s)
            try s.check(entry.isRunnable, "still allowed: the form made it", got: "\(entry.status)")
        }
    }

    private static func waitForAllow(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let automations = s.app.store.automations
        try await s.step("Another program changes PROMPT.md", within: .seconds(30)) {
            try changedPrompt.write(
                to: folder.appending(path: "PROMPT.md"),
                atomically: true,
                encoding: .utf8
            )
        } expect: {
            let entry = try row(of: automations, s: s)
            try s.check(entry.allowRequest != nil, "it waits for Allow", got: "\(entry.status)")
            try s.check(s.ui.showsText(waits, in: settings), "“\(waits)” in the row", got: "not there")
            let tick = try tick(in: settings, s: s)
            try s.check(!tick.isEnabled, "the tick inactive", got: "active")
            let run = try s.ui.accessibleButton("Run now", in: settings)
            try s.check(!run.isEnabled, "Run now inactive", got: "active")
            _ = try s.ui.accessibleButton("Allow", in: settings)
        }
        await s.shot("waiting", of: settings)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            let entry = try row(of: automations, s: s)
            try s.check(entry.isRunnable, "allowed", got: "\(entry.status)")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
            try s.check(try tick(in: settings, s: s).isEnabled, "the tick active", got: "inactive")
            _ = try s.notice("\(name) allowed", in: settings)
        }
    }

    /// The switch takes PROMPT.md to Split and Preview, whose page draws its Markdown, and Editor gives the code
    /// its text and its whole width back.
    private static func previewPrompt(_ s: ScenarioContext, settings: NSWindow) async throws {
        var width: CGFloat = 0
        try await s.step("Click PROMPT.md") {
            try s.user.press(try s.ui.accessibleButton("PROMPT.md", in: settings))
        } expect: {
            let editor = try s.ui.editorText(in: settings)
            try ScenarioCheckFailure.requireEqual(editor.string, changedPrompt, "the prompt")
            try s.requireMarkdownMode(.editor, in: settings)
            width = editor.frame.width
        }

        for mode in [MarkdownViewMode.split, .preview] {
            try await s.step("Click \(mode.rawValue.capitalized) on the switch", within: .seconds(30)) {
                try s.clickMarkdownMode(mode, in: settings)
            } expect: {
                try s.requireMarkdownMode(mode, in: settings)
                try await s.requireMarkdownPage("#md-root h1", holds: changedTitle, in: settings)
            }
            await s.shot("prompt-\(mode.rawValue)", of: settings)
        }

        try await s.step("Click Editor on the switch") {
            try s.clickMarkdownMode(.editor, in: settings)
        } expect: {
            try s.requireMarkdownMode(.editor, in: settings)
            let editor = try s.ui.editorText(in: settings)
            try ScenarioCheckFailure.requireEqual(editor.string, changedPrompt, "the prompt")
            try ScenarioCheckFailure.requireEqual(editor.frame.width, width, "the code's width")
        }
        await s.shot("prompt-editor", of: settings)
    }

    /// About a hundred lines of Russian prose, most of them wrapping many times at the editor's width.
    private static let longPrompt: String = {
        let sentence =
            "Проверь журнал за ночь, выпиши ошибки и предупреждения, сгруппируй их по сервисам и коротко "
            + "объясни, что случилось и почему это важно для дежурного инженера. "
        return (0..<100).map { String(repeating: sentence, count: $0 % 6) }.joined(separator: "\n")
    }()

    /// The editor is as tall as its wrapped lines at once, and neither the scroller nor the wheel changes that or
    /// moves the text past what they ask; a new width keeps the text at the top in place.
    private static func scrollLongPrompt(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        try await s.step("Another program writes a long PROMPT.md", within: .seconds(30)) {
            try longPrompt.write(to: folder.appending(path: "PROMPT.md"), atomically: true, encoding: .utf8)
        } expect: {
            _ = try s.ui.accessibleButton("Allow", in: settings)
        }
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
        }
        var shown: NSTextView?
        var height: CGFloat = 0
        try await s.step("Click PROMPT.md") {
            try s.user.press(try s.ui.accessibleButton("PROMPT.md", in: settings))
        } expect: {
            let editor = try s.ui.editorText(in: settings)
            try ScenarioCheckFailure.requireEqual(editor.string, longPrompt, "the long prompt")
            let laidOut = try s.found(editor.textLayoutManager, "its layout").usageBoundsForTextContainer.maxY
            try ScenarioCheckFailure.requireEqual(editor.frame.height, ceil(laidOut), "the editor’s height")
            shown = editor
            height = editor.frame.height
        }
        await s.shot("long-prompt", of: settings)
        let editor = try s.found(shown, "the editor")
        let scroll = try s.found(editor.enclosingScrollView, "its scroll view")
        let scroller = try s.found(scroll.verticalScroller, "its scroller")
        let keepsHeight = { () throws(ScenarioCheckFailure) in
            try ScenarioCheckFailure.requireEqual(editor.frame.height, height, "the editor’s height")
        }
        var top: CGFloat = 0
        let drags = 5
        let step = (scroller.bounds.height - 8) / CGFloat(drags)
        for drag in 0..<drags {
            try await s.step("Drag the scroller down, part \(drag + 1) of \(drags)") {
                let start = NSPoint(x: scroller.bounds.midX, y: 4 + step * CGFloat(drag))
                let point = scroller.convert(start, to: nil)
                try s.user.drag(at: point, by: NSSize(width: 0, height: step), in: settings)
            } expect: {
                try keepsHeight()
                let now = scroll.contentView.bounds.minY
                try s.check(now > top, "the text further down than \(top)", got: "\(now)")
                top = now
            }
        }
        try ScenarioCheckFailure.requireEqual(top, height - scroll.contentView.bounds.height, "the text at its end")

        let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        for tick in 1...30 {
            try await s.step("Turn the wheel up, tick \(tick)") {
                try s.user.scroll(at: middle, by: NSSize(width: 0, height: -30), in: settings)
            } expect: {
                try keepsHeight()
                try ScenarioCheckFailure.requireEqual(scroll.contentView.bounds.minY, top - 30, "the text’s place")
                top -= 30
            }
        }

        let rowHeight = try s.found(editor.defaultParagraphStyle, "the line’s style").minimumLineHeight
        let shownFirst = try s.found(rowStart(of: editor), "the top row")
        let width = editor.frame.width
        let wide = settings.contentLayoutRect.size
        try await s.step("Narrow the window") {
            settings.setContentSize(NSSize(width: wide.width - 80, height: wide.height))
        } expect: {
            try s.check(editor.frame.width < width, "the text narrower than \(width)", got: "\(editor.frame.width)")
            let screen = editor.firstRect(forCharacterRange: NSRange(location: shownFirst, length: 1), actualRange: nil)
            let place = editor.convert(settings.convertFromScreen(screen), from: nil).minY
            let top = scroll.contentView.bounds.minY
            try s.check(abs(place - top) < rowHeight, "the same text at the top, at \(top)", got: "at \(place)")
        }
        try await s.step("Widen the window back") {
            settings.setContentSize(wide)
        } expect: {
            try ScenarioCheckFailure.requireEqual(editor.frame.width, width, "the text’s width")
            try ScenarioCheckFailure.requireEqual(rowStart(of: editor), shownFirst, "the first character in sight")
        }
    }

    /// The offset of the first character of the top row in sight of `editor`.
    private static func rowStart(of editor: NSTextView) -> Int? {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager else { return nil }
        let top = editor.visibleRect.minY
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: top)) else { return nil }
        let below = top - fragment.layoutFragmentFrame.minY
        let row = fragment.textLineFragments.first { $0.typographicBounds.maxY > below }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return row.map { start + $0.characterRange.location }
    }

    private static func changeMode(_ s: ScenarioContext, settings: NSWindow) async throws {
        let automations = s.app.store.automations
        try await s.step("Click Run automations") {
            try s.user.press(try s.ui.accessibleButton("Run automations", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("While Drakkar is open", in: settings)
            _ = try s.ui.accessibleButton("Off", in: settings)
        }
        await s.shot("mode-menu", of: settings)

        try await s.step("Choose Off") {
            try s.user.press(try s.ui.accessibleButton("Off", in: settings))
        } expect: {
            try ScenarioCheckFailure.requireEqual(automations.mode, .off, "the mode")
            try s.check(!s.ui.showsText("scheduled", in: settings), "“scheduled” gone", got: "still there")
            try s.check(try s.ui.accessibleButton("Run now", in: settings).isEnabled, "Run now works", got: "inactive")
        }

        try await s.step("Choose Always again") {
            try s.user.press(try s.ui.accessibleButton("Run automations", in: settings))
            try s.user.press(try s.ui.accessibleButton("Always", in: settings))
        } expect: {
            try ScenarioCheckFailure.requireEqual(automations.mode, .always, "the mode")
            try s.check(s.ui.showsText("scheduled", in: settings), "“scheduled” back", got: "not there")
        }
    }

    private static func deleteAndUndo(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let notice = "Deleted \(name)"
        try await s.step("Click Delete") {
            try s.user.press(try s.ui.accessibleButton("Delete", in: settings))
        } expect: {
            try s.check(!s.disk.exists(folder), "the folder gone", got: "still there")
            try s.check(s.ui.showsText("No automations yet", in: settings), "the empty page", got: "not there")
            let shown = try s.notice(notice, in: settings)
            _ = try s.ui.button("Undo", in: settings, inside: shown)
        }

        try await s.step("Click Undo") {
            let shown = try s.notice(notice, in: settings)
            try s.user.press(try s.ui.button("Undo", in: settings, inside: shown))
        } expect: {
            try s.check(s.disk.exists(folder.appending(path: newFile)), "the folder back", got: "no folder")
            _ = try s.ui.accessibleButton(name, in: settings)
        }
    }
}
