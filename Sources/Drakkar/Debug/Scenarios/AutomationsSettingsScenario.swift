#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Settings › Automations on the real background program with the fake agent: + Add, a name that can't be saved and
/// one that can, the tick, Run now with its live output and Stop all, a finished run in Runs; the tree: New file with
/// a taken name, a file in a folder shown alone, a folder that collapses with the file still shown, the arrows and ↵,
/// Run now from a row's menu with the file still shown, a skill's form and its file; a field of General; Tasks at once,
/// its last field, in the file only when not the default; Run now and Stop as icons; a file changed from outside waits
/// for Allow with its tick inactive, the yellow block in groups Added, Removed and Changed; the prompt in
/// Split, Preview and Editor; a long prompt of wrapped lines keeps still as it scrolls; the mode; the servers asked
/// only on entering Tools; a tool of a folder bound to another project, marked, with the automation standing until it
/// is off; a secret not in Connections: failed without the next run, the dot on Tools, its group first, marked
/// missing, Add connection… filled in with it, unticked to go on; Built-in in Tools: the commands the agent listed, × and the Commands box; Delete and its
/// Undo; with a project open, a run's report opens in the Inbox or Archive, a
/// run with none shows its page, and Show output shows the page of any.
///
/// The launch's data folder is not the user's, so nothing reaches launchd: the program is started by hand.
enum AutomationsSettingsScenario {
    static let untitled = "Untitled"
    static let name = "Morning logs"
    static let slug = "untitled"
    static let emptyName = "Couldn’t save: the name is empty"
    static let takenFile = "the automation already has PROMPT.md"
    static let newFile = "notes.md"
    static let dataFolder = "data"
    static let dataFile = "data/known.md"
    static let folderFile = "data/plan.md"
    /// What a finished run leaves in its folder, the row between the two above.
    static let lastRunFile = "data/last-run.txt"
    static let newSkill = "new-skill"
    static let reportTitle = "Morning logs: two errors"
    static let waits = "waits for Allow"
    static let changedTitle = "Changed from outside"
    static let changedPrompt = "# \(changedTitle)\n\nRead the logs.\n"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Automations/AutomationToolBroker.swift",
            "Sources/Drakkar/AutomationAssembly.swift",
            "Sources/DrakkarModel/Automations/",
            "Sources/DrakkarModel/MCP/AutomationMCPTools.swift",
            "Sources/DrakkarState/Automations/AutomationsPage.swift",
            "Sources/DrakkarUI/Settings/AutomationsPage.swift",
            "Sources/DrakkarState/Automations/AutomationsPageState.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationsPage.swift",
            "Sources/DrakkarState/Automations/AutomationsPageActions.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationsActions.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationTree.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationPane.swift",
            "Sources/DrakkarUI/Settings/SettingsAllowBox.swift",
            "Sources/DrakkarState/App/AllowRow.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationGeneral.swift",
            "Sources/DrakkarUI/Components/ProjectChoiceMenu.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationFiles.swift",
            "Sources/DrakkarUI/Settings/SettingsTreeNameRow.swift",
            "Sources/DrakkarUI/Settings/SettingsTreeKeys.swift",
            "Sources/DrakkarState/TreeNavigation.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowEditor.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowPreview.swift",
            "Sources/DrakkarUI/Files/FilesBars.swift",
            "Sources/Drakkar/Debug/Scenarios/SettingsEditorProbes.swift",
            "Sources/Drakkar/Debug/Scenarios/AutomationsSettingsScenario+DiskChange.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationTools.swift",
            "Sources/DrakkarUI/Settings/SettingsAutomationRuns.swift",
            "Sources/DrakkarUI/Settings/SettingsWindowController.swift",
            "Sources/DrakkarUI/Settings/SettingsModel.swift",
            "Sources/DrakkarUI/Settings/SettingsPages.swift",
            "Sources/DrakkarUI/App/AppChrome.swift",
            "Sources/DrakkarState/Automations/AutomationsApp.swift",
            "Sources/DrakkarState/Automations/AutomationsStore.swift",
            "Sources/DrakkarState/Automations/AutomationFolderEdits.swift",
            "Sources/DrakkarState/Automations/AutomationWrites.swift",
            "Sources/DrakkarState/Automations/InboxStore.swift",
            "Sources/DrakkarUI/Window/WindowCoordinator.swift",
            "Sources/DrakkarServices/Automations/",
            "Sources/DrakkarHost/Automations/",
            "Sources/Drakkar/MacAutomationParts.swift",
            "Sources/DrakkarLocalFiles/Claude/",
        ),
        summary: "Settings › Automations: + Add, rename in place, the tick, Run now (an icon) with the fake agent, "
            + "Runs, Tasks at once last on General and in the file, Project offering a closed project of a Welcome "
            + "group with its filter, the "
            + "file tree, a file changed from outside waits for Allow with the tick inactive, the prompt in Split, "
            + "Preview and Editor, a long wrapped prompt keeps still as it scrolls, the mode, Tools with a tool of a "
            + "folder bound to another project, a connection missing from Connections, Delete and Undo, "
            + "a run's report in the Inbox, an earlier failure to Archive quietly after a run that went well, a file "
            + "typed in while another program changes or deletes it: nothing written, the bar of Files over the "
            + "editor, Keep mine and Take the disk version"
    ) { s in
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        let folder = support.appending(path: "automations/\(slug)", directoryHint: .isDirectory)
        let automations = s.app.store.automations
        try await s.prepare("The fake agent is the agent of the runs, and it hangs until it is stopped") {
            let hanging = s.root.url.appending(path: "hanging-claude")
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = try FakeClaude.program(at: hanging, variables: ["FAKE_CLAUDE_HANG": "1"])
            await s.app.store.appSettings.save(settings)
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
        try await walkTree(s, settings: settings)
        try await walkTreeByKeys(s, settings: settings)
        try await runNowFromMenu(s, settings: settings)
        try await skillFormAndFile(s, settings: settings)
        try await clickAutomation(s, settings: settings)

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
        try await tasksAtOnce(s, settings: settings, folder: folder)
        try await projectFilter(s, settings: settings)

        try await waitForAllow(s, settings: settings, folder: folder)
        try await previewPrompt(s, settings: settings)
        try await scrollLongPrompt(s, settings: settings, folder: folder)
        try await fileChangedOnDisk(s, settings: settings, folder: folder)
        try await clickAutomation(s, settings: settings)
        try await changeMode(s, settings: settings)
        try await connectionTools(s, settings: settings, support: support)
        try await builtInTools(s, settings: settings)
        try await deleteAndUndo(s, settings: settings, folder: folder)
        try await runsInInbox(s, settings: settings)
    }

    /// The choice `label` in the open list of the field `field`, whole in the window as the user sees it: the button
    /// of the list that reads it.
    static func option(
        _ label: String,
        of field: String = "Tasks at once",
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> AccessibleElement {
        let elements = s.ui.accessibleElements(in: window)
        let start = try s.found(
            elements.firstIndex { $0.role == .button && $0.reads(field) },
            "the field \(field)",
            got: s.ui.buttonSummary(in: window)
        )
        // A list hung out of its scroll view is drawn over the page, read before the fields.
        let found =
            elements[(start + 1)...].first { $0.role == .button && $0.reads(label) }
            ?? elements[..<start].last { $0.role == .button && $0.reads(label) }
        let option = try s.found(found, "“\(label)” in the list of \(field)", got: s.ui.buttonSummary(in: window))
        // A list cut off by the window's edge would hide the choice from the user while VoiceOver still reached it.
        let frame = option.object.accessibilityFrame?() ?? .zero
        let shown = window.contentView.map { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) } ?? nil
        try s.check(
            shown.map { $0.contains(frame) } == true,
            "“\(label)” of \(field) whole in the window",
            got: "\(frame) in \(String(describing: shown))"
        )
        return option
    }

    /// Fails unless `name` is an icon button: a square of `size-control-sm` with no words, its tooltip its name.
    private static func requireIconButton(_ name: String, in window: NSWindow, s: ScenarioContext) throws {
        let elements = s.ui.accessibleElements(in: window)
        let index = try s.found(
            elements.firstIndex { $0.role == .button && $0.name == name },
            "a “\(name)” button",
            got: s.ui.buttonSummary(in: window)
        )
        let button = elements[index]
        let help = button.object.accessibilityHelp?() ?? nil
        try ScenarioCheckFailure.requireEqual(help, name, "the tooltip of “\(name)”")
        let frame = button.object.accessibilityFrame?() ?? .zero
        let side = DesignTokens.Size.controlSm
        try s.check(
            abs(frame.width - side) <= 1 && abs(frame.height - side) <= 1,
            "“\(name)” a square of \(side)",
            got: "\(frame.size)"
        )
        let words = elements[(index + 1)...].prefix { $0.depth > button.depth }.filter { $0.role == .staticText }
        try s.check(words.isEmpty, "no words on “\(name)”", got: "\(words.map(\.name))")
    }

    /// Tasks at once, the last field of General, after Agent: a choice goes to `automation.json` as the form's own
    /// change, and the default leaves the file without it.
    private static func tasksAtOnce(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let automations = s.app.store.automations
        let file = folder.appending(path: Automation.fileName)
        func saved() -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        let fields = ["Project", "When", "Run first", "Run after", "Show in Inbox", "Model"]
        try await s.step("Look at General: Tasks at once is its last field, after Agent, at 3, and not in the file") {
        } expect: {
            let elements = s.ui.accessibleElements(in: settings)
            let field = try s.found(
                elements.lastIndex { $0.role == .button && $0.reads("Tasks at once") },
                "the field Tasks at once",
                got: s.ui.buttonSummary(in: settings)
            )
            try ScenarioCheckFailure.requireEqual(elements[field].value, "3", "Tasks at once")
            let agent = elements.firstIndex { $0.role == .staticText && $0.name == "Agent" }
            try s.check(agent.map { $0 < field } == true, "Agent before Tasks at once", got: "after it or none")
            let after = elements[(field + 1)...].filter { element in
                element.role == .button && fields.contains { element.reads($0) }
            }
            try s.check(after.isEmpty, "no field after it", got: "\(after.map(\.name))")
            try s.check(!saved().contains("tasks_at_once"), "nothing of it in the file", got: saved())
        }
        try await s.step("Click Tasks at once: 1 to 10 over the field, all in sight, the default marked") {
            try s.user.press(try s.ui.accessibleButton("Tasks at once", in: settings))
        } expect: {
            for count in Automation.tasksAtOnceRange {
                _ = try option("\(count)", in: settings, s: s)
            }
            let current = try option("3", in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(current.name, "3, default", "the default's row")
        }
        await s.shot("tasks-at-once", of: settings)
        try await s.step("Choose 5: in the file, and still allowed") {
            try s.user.press(try option("5", in: settings, s: s))
        } expect: {
            let parsed = try? Automation.parse(Data(saved().utf8))
            try ScenarioCheckFailure.requireEqual(parsed?.tasksAtOnce, 5, "tasks_at_once in \(Automation.fileName)")
            try s.check(
                saved().contains(#""tasks_at_once" : 5"#) || saved().contains(#""tasks_at_once":5"#),
                "the key as the file names it",
                got: saved()
            )
            let entry = try row(of: automations, s: s)
            try s.check(entry.isRunnable, "still allowed: the form changed it", got: "\(entry.status)")
            try ScenarioCheckFailure.requireEqual(
                try s.ui.accessibleButton("Tasks at once", in: settings).value,
                "5",
                "Tasks at once"
            )
        }
        try await s.step("Click Tasks at once") {
            try s.user.press(try s.ui.accessibleButton("Tasks at once", in: settings))
        } expect: {
            _ = try option("3", in: settings, s: s)
        }
        try await s.step("Choose 3, the default: the file without it") {
            try s.user.press(try option("3", in: settings, s: s))
        } expect: {
            let parsed = try? Automation.parse(Data(saved().utf8))
            try ScenarioCheckFailure.requireEqual(parsed?.tasksAtOnce, 3, "Tasks at once read back")
            try s.check(!saved().contains("tasks_at_once"), "the default not written", got: saved())
        }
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
        try await s.step("Look at Run now: an icon, named by its tooltip") {
        } expect: {
            try requireIconButton("Run now", in: settings, s: s)
        }
        try await s.step("Click Run now", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Run now", in: settings))
        } expect: {
            try s.check(automations.running.count == 1, "a run under way", got: "\(automations.running.count)")
            try requireIconButton("Stop", in: settings, s: s)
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
        try await s.prepare("The fake agent answers and ends") {
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"]
            await s.app.store.appSettings.save(settings)
        }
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

    /// `New file` in the menu of the row `row`, the name's field taking its place in the tree.
    private static func startNaming(from row: String, _ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Right-click \(row) in the tree") {
            try s.user.showMenu(of: try rowMenu(row, in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("New file", in: settings)
        }

        try await s.step("Choose New file") {
            try s.user.press(try s.ui.accessibleButton("New file", in: settings))
        } expect: {
            try s.check(s.ui.showsText("New file name", in: settings), "the name's field", got: "not there")
            try s.check(s.ui.showsText("↵ create · Esc cancel", in: settings), "the key hint", got: "no hint")
        }

        try await s.step("Click the name") {
            try s.user.focus(try nameField(in: settings, s: s))
        } expect: {
            let field = try nameField(in: settings, s: s)
            try s.check(field.currentEditor() != nil, "the name focused", got: s.ui.focus(in: settings))
        }
    }

    /// New file from the automation's row: a taken name stays with the reason, a free one is a file that opens and
    /// needs no new Allow.
    private static func nameFile(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        try await startNaming(from: name, s, settings: settings)
        await s.shot("file-name", of: settings)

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
            try s.requireRow(newFile, isLit: true, in: settings)
        }

        try await startNaming(from: name, s, settings: settings)
        try await s.step("Type \(dataFile) and press ↵") {
            s.user.type(dataFile + "\n", in: settings)
        } expect: {
            try s.check(s.disk.exists(folder.appending(path: dataFile)), "\(dataFile) on disk", got: "no file")
            _ = try s.ui.accessibleButton(dataFolder, in: settings)
            try s.requireRow(dataFile, isLit: true, in: settings)
        }

        try await startNaming(from: dataFolder, s, settings: settings)
        await s.shot("file-name-in-folder", of: settings)
        try await s.step("Type the name without its folder and press ↵") {
            s.user.type("plan.md\n", in: settings)
        } expect: {
            try s.check(s.disk.exists(folder.appending(path: folderFile)), "\(folderFile) on disk", got: "no file")
            try s.requireRow(folderFile, isLit: true, in: settings)
        }
    }

    /// A file shows alone from the top of the panel; a folder collapses with it still shown.
    private static func walkTree(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(dataFile) in the tree") {
            try s.user.press(try s.ui.accessibleButton(dataFile, in: settings))
        } expect: {
            try s.requireRow(dataFile, isLit: true, in: settings)
            _ = try s.ui.editorText(in: settings)
            for gone in ["Run now", "Tools", "Runs", "Delete"] {
                try s.check(s.ui.accessibleButtons(gone, in: settings).isEmpty, "no \(gone) over a file", got: "there")
            }
            try s.check(!s.ui.showsText("not scheduled", in: settings), "no status over a file", got: "there")
        }
        await s.shot("file-open", of: settings)

        try await s.step("Click the folder \(dataFolder)") {
            try s.user.press(try s.ui.accessibleButton(dataFolder, in: settings))
        } expect: {
            try s.requireNoRow(dataFile, in: settings)
            try s.requireRow(dataFolder, isLit: true, in: settings)
            _ = try s.ui.editorText(in: settings)
            try s.check(s.ui.accessibleButtons("Tools", in: settings).isEmpty, "the file still shown", got: "settings")
        }
        await s.shot("folder-collapsed", of: settings)

        try await s.step("Click the folder \(dataFolder) again") {
            try s.user.press(try s.ui.accessibleButton(dataFolder, in: settings))
        } expect: {
            try s.requireRow(dataFile, isLit: true, in: settings)
            try s.requireRow(dataFolder, isLit: false, in: settings)
        }
    }

    /// The arrows go along the rows and show what they reach; a folder only takes the light, and ↵ folds it.
    ///
    /// In the editor the keys are the editor's, and a click on a row brings them back.
    private static func walkTreeByKeys(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Press ↑ on \(dataFile)") {
            s.user.postKey(String(Arrow.up), [], in: settings)
        } expect: {
            try s.requireRow(dataFolder, isLit: true, in: settings)
            try s.requireRow(dataFile, isLit: false, in: settings)
            _ = try s.ui.editorText(in: settings)
        }

        try await s.step("Press ↵ on the folder \(dataFolder)") {
            s.user.postKey("\r", [], in: settings)
        } expect: {
            try s.requireNoRow(dataFile, in: settings)
            try s.requireRow(dataFolder, isLit: true, in: settings)
            _ = try s.ui.editorText(in: settings)
        }

        try await s.step("Press → on the collapsed folder") {
            s.user.postKey(String(Arrow.right), [], in: settings)
        } expect: {
            try s.requireRow(dataFile, isLit: false, in: settings)
            try s.requireRow(dataFolder, isLit: true, in: settings)
        }

        try await s.step("Press → on the expanded folder") {
            s.user.postKey(String(Arrow.right), [], in: settings)
        } expect: {
            try s.requireRow(dataFile, isLit: true, in: settings)
            try s.requireRow(dataFolder, isLit: false, in: settings)
        }

        try await s.step("Press ↓ to \(lastRunFile)") {
            s.user.postKey(String(Arrow.down), [], in: settings)
        } expect: {
            try s.requireRow(lastRunFile, isLit: true, in: settings)
        }

        try await s.step("Press ← to its folder") {
            s.user.postKey(String(Arrow.left), [], in: settings)
        } expect: {
            try s.requireRow(dataFolder, isLit: true, in: settings)
            try s.requireRow(lastRunFile, isLit: false, in: settings)
        }

        try await s.step("Click into the editor and press ↓") {
            settings.makeFirstResponder(try s.ui.editorText(in: settings))
            s.user.postKey(String(Arrow.down), [], in: settings)
        } expect: {
            try s.requireRow(dataFolder, isLit: true, in: settings)
            // The caret moving tells that the key reached the editor, and not the tree.
            let caret = try s.ui.editorText(in: settings).selectedRange().location
            try s.check(caret > 0, "the caret moved down the text", got: "at \(caret)")
        }

        try await s.step("Click \(dataFile), then press ↓") {
            try s.user.press(try s.ui.accessibleButton(dataFile, in: settings))
            s.user.postKey(String(Arrow.down), [], in: settings)
        } expect: {
            try s.requireRow(lastRunFile, isLit: true, in: settings)
        }

        try await s.step("Press ↑ ↑ ↑ ↑ to \(name)") {
            for _ in 0..<4 { s.user.postKey(String(Arrow.up), [], in: settings) }
        } expect: {
            try s.requireRow(name, isLit: true, in: settings)
            _ = try s.ui.accessibleButton("Project", in: settings)
        }
    }

    /// `Run now` of an automation's menu runs it and leaves the file on the screen.
    private static func runNowFromMenu(_ s: ScenarioContext, settings: NSWindow) async throws {
        let automations = s.app.store.automations
        let id = try s.found(automations.entry(slug: slug)?.automation?.id, "its id")
        try await s.step("Click \(dataFile) in the tree") {
            try s.user.press(try s.ui.accessibleButton(dataFile, in: settings))
        } expect: {
            try s.requireRow(dataFile, isLit: true, in: settings)
        }

        try await s.step("Right-click \(name) in the tree") {
            try s.user.showMenu(of: try rowMenu(name, in: settings, s: s))
        } expect: {
            try s.check(try s.ui.accessibleButton("Run now", in: settings).isEnabled, "Run now works", got: "inactive")
            _ = try s.ui.editorText(in: settings)
        }

        let before = await automations.runs(of: id).count
        try await s.step("Choose Run now", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Run now", in: settings))
        } expect: {
            let runs = await automations.runs(of: id)
            try ScenarioCheckFailure.requireEqual(runs.count, before + 1, "the runs")
            try ScenarioCheckFailure.requireEqual(runs.first?.status, .done, "the last run’s status")
            try s.requireRow(dataFile, isLit: true, in: settings)
            _ = try s.ui.editorText(in: settings)
        }
    }

    /// A skill's row shows its form alone, and its `SKILL.md` a row of its own under it.
    private static func skillFormAndFile(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Right-click \(name) in the tree") {
            try s.user.showMenu(of: try rowMenu(name, in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("New skill", in: settings)
        }

        try await s.step("Choose New skill") {
            try s.user.press(try s.ui.accessibleButton("New skill", in: settings))
        } expect: {
            try s.requireRow(newSkill, isLit: true, in: settings)
            try s.check(s.ui.showsText("Loads when", in: settings), "the skill's form", got: "not there")
            _ = try s.ui.accessibleButton("Delete skill", in: settings)
            _ = try s.ui.accessibleButton(AutomationSkillFile.fileName, in: settings)
            try s.requireNoMarkdownSwitch(in: settings)
        }
        await s.shot("skill-form", of: settings)

        try await s.step("Click \(AutomationSkillFile.fileName) in the tree") {
            try s.user.press(try s.ui.accessibleButton(AutomationSkillFile.fileName, in: settings))
        } expect: {
            try s.requireRow(AutomationSkillFile.fileName, isLit: true, in: settings)
            try s.requireMarkdownMode(.editor, in: settings)
            try s.check(!s.ui.showsText("Loads when", in: settings), "the form gone", got: "still there")
            try s.check(s.ui.accessibleButtons("Delete skill", in: settings).isEmpty, "no Delete skill", got: "there")
        }
        await s.shot("skill-file", of: settings)
    }

    /// A click on the automation's row always shows its General.
    private static func clickAutomation(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(name) in the tree") {
            try s.user.press(try s.ui.accessibleButton(name, in: settings))
        } expect: {
            try s.requireRow(name, isLit: true, in: settings)
            _ = try s.ui.accessibleButton("Project", in: settings)
            _ = try s.ui.accessibleButton("Tools", in: settings)
        }
    }

    /// The right-click area of the tree's row `row`.
    private static func rowMenu(
        _ row: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> FlowRowMenuView {
        let areas = s.ui.views(in: window).compactMap { $0 as? FlowRowMenuView }
        return try s.found(areas.first { $0.label == "Menu for \(row)" }, "the row \(row)")
    }

    /// The field of a new file's name in the tree, by its placeholder.
    private static func nameField(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSTextField {
        let fields = s.ui.views(in: window).compactMap { $0 as? NSTextField }
        let field = fields.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "name.md" }
        return try s.found(field, "the field of the name")
    }

    private static func waitForAllow(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let automations = s.app.store.automations
        let settingsFile = folder.appending(path: Automation.fileName)
        // The tools an edit from outside gives: `tools` of automation.json changed with `change`.
        func changeTools(_ change: (inout [String]) -> Void) throws {
            var automation = try Automation.parse(try Data(contentsOf: settingsFile))
            change(&automation.tools)
            try automation.encoded().write(to: settingsFile)
        }
        // The groups of the yellow block and the rows under them, read under its Allow, and nothing else there.
        func requireAllowRows(_ rows: [String]) throws(ScenarioCheckFailure) {
            let shown = s.ui.texts(after: "Allow", count: rows.count + 1, in: settings)
            try ScenarioCheckFailure.requireEqual(Array(shown.prefix(rows.count)), rows, "the yellow block")
            try s.check(
                shown.count == rows.count || !["Added", "Removed", "Changed"].contains(shown[rows.count]),
                "no other group",
                got: shown.joined(separator: " | ")
            )
        }
        try await s.step(
            "Another program changes PROMPT.md and gives the commands git log and git show and Web search",
            within: .seconds(30)
        ) {
            try changedPrompt.write(
                to: folder.appending(path: "PROMPT.md"),
                atomically: true,
                encoding: .utf8
            )
            try changeTools { $0 += ["bash(git log)", "bash(git show)", AutomationToolName.webSearchName] }
        } expect: {
            let entry = try row(of: automations, s: s)
            try s.check(entry.allowRequest != nil, "it waits for Allow", got: "\(entry.status)")
            try s.check(s.ui.showsText(waits, in: settings), "“\(waits)” in the row", got: "not there")
            let tick = try tick(in: settings, s: s)
            try s.check(!tick.isEnabled, "the tick inactive", got: "active")
            let run = try s.ui.accessibleButton("Run now", in: settings)
            try s.check(!run.isEnabled, "Run now inactive", got: "active")
            _ = try s.ui.accessibleButton("Allow", in: settings)
            try requireAllowRows([
                "Added", "Commands: only git log, git show, writing only to data/", "Web search", "Changed",
                "PROMPT.md", Automation.fileName,
            ])
        }
        await s.shot("waiting", of: settings)

        try await s.step("Right-click \(name) while it waits") {
            try s.user.showMenu(of: try rowMenu(name, in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("New skill", in: settings)
            let runs = s.ui.accessibleButtons("Run now", in: settings)
            try s.check(runs.count == 2, "Run now on the panel and in the menu", got: "\(runs.count)")
            try s.check(runs.allSatisfy { !$0.isEnabled }, "both inactive", got: "\(runs.map(\.isEnabled))")
        }

        try await s.step("Click Automations in the page list") {
            try s.user.press(try s.ui.accessibleButton(SettingsPage.automations.title, in: settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("New skill", in: settings).isEmpty, "the menu closed", got: "open")
        }

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            let entry = try row(of: automations, s: s)
            try s.check(entry.isRunnable, "allowed", got: "\(entry.status)")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
            try s.check(try tick(in: settings, s: s).isEnabled, "the tick active", got: "inactive")
            _ = try s.notice("\(name) allowed", in: settings)
        }

        try await s.step("Another program takes Web search away", within: .seconds(30)) {
            try changeTools { $0.removeAll { $0 == AutomationToolName.webSearchName } }
        } expect: {
            let entry = try row(of: automations, s: s)
            try s.check(entry.allowRequest != nil, "it waits for Allow", got: "\(entry.status)")
            _ = try s.ui.accessibleButton("Allow", in: settings)
            try requireAllowRows(["Removed", "Web search", "Changed", Automation.fileName])
        }
        await s.shot("waiting-removed", of: settings)

        try await s.step("Click Allow for the tool taken away") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            let entry = try row(of: automations, s: s)
            try s.check(entry.isRunnable, "allowed", got: "\(entry.status)")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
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
            try await s.step(
                "Press \(mode.rawValue.capitalized) on the switch as VoiceOver does",
                within: .seconds(30)
            ) {
                try s.pressMarkdownMode(mode, in: settings)
            } expect: {
                try s.requireMarkdownMode(mode, in: settings)
                try await s.requireMarkdownPage("#md-root h1", holds: changedTitle, in: settings)
            }
            await s.shot("prompt-\(mode.rawValue)", of: settings)
        }

        try await s.step("Press Editor on the switch as VoiceOver does") {
            try s.pressMarkdownMode(.editor, in: settings)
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
        let roomWithoutBox = try s.ui.editorText(in: settings).enclosingScrollView?.contentView.bounds.height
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
            let room = editor.enclosingScrollView?.contentView.bounds.height
            try ScenarioCheckFailure.requireEqual(room, roomWithoutBox, "the room for the text, the box gone")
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

    /// With no connections, Connections is a group of the list with its note and links; connections from an earlier
    /// launch stay unasked until the next entry into Tools, which asks the MCP servers and leaves SSH alone; one in a
    /// folder is a group of its own by its full name.
    private static func connectionTools(_ s: ScenarioContext, settings: NSWindow, support: URL) async throws {
        let connections = s.app.store.connections
        let noneYet = "None yet: a connection is how the agent reaches logs, chats or a server."
        try await s.step("Click Tools with no connections yet") {
            try s.user.press(try s.found(s.ui.accessibleButtons("Tools", in: settings).last, "the section Tools"))
        } expect: {
            try s.check(connections.snapshot.entries.isEmpty, "no connections", got: "\(connections.snapshot.entries)")
            try s.check(s.ui.showsText(noneYet, in: settings), "the note of the group", got: "not there")
            try s.check(!s.ui.showsText("No connections yet", in: settings), "no block of its own", got: "still there")
            _ = try s.ui.accessibleButton("Add connection…", in: settings)
        }
        await s.shot("tools-no-connections", of: settings)
        try await s.step("Click General") {
            try s.user.press(try s.found(s.ui.accessibleButtons("General", in: settings).last, "the section General"))
        } expect: {
            try s.check(!s.ui.showsText(noneYet, in: settings), "Tools left", got: "still there")
        }
        try await s.prepare("An earlier launch left two MCP servers and an SSH host in the files") {
            let script = support.appending(path: "fake-server.sh", directoryHint: .notDirectory)
            try AutomationsHarnessFixture.serverScript.write(to: script, atomically: true, encoding: .utf8)
            let path = script.path(percentEncoded: false)
            let logs = [("search", "Search log lines"), ("tail", "Follow the logs")]
            let metrics = [("query", "Query a metric")]
            let host = SSHServer(host: "127.0.0.1", port: 1, user: "deploy", key: .file("~/.ssh/id_ed25519"))
            let server = AutomationsHarnessFixture.server(script:tools:)
            try await ConnectionsSettingsScenario.writePastTheStore(
                [
                    Connection(name: "logs", kind: .mcpStdio(server(path, logs))),
                    Connection(name: "metrics", kind: .mcpStdio(server(path, metrics))),
                    Connection(name: "prod-logs", kind: .ssh(host)),
                    Connection(name: "primrose.landing", kind: .ssh(host)),
                    Connection(name: "primrose.prod", kind: .ssh(host)),
                    Connection(name: "prod", kind: .ssh(host)),
                ],
                s: s
            )
            try s.check(
                connections.listings.statuses.isEmpty,
                "nothing asked on General",
                got: "\(connections.listings.statuses)"
            )
        }

        // The page list comes first.
        try await s.step("Click Tools") {
            try s.user.press(try s.found(s.ui.accessibleButtons("Tools", in: settings).last, "the section Tools"))
        } expect: {
            for tool in ["logs.search", "logs.tail", "metrics.query", "prod-logs.exec", "primrose.landing.exec"] {
                try s.check(s.ui.showsText(tool, in: settings), "the tool \(tool)", got: "not there")
            }
            // A connection in a folder is its group by its full name, in the order of Settings › Connections.
            for group in ["primrose.landing", "primrose.prod", "prod"] {
                try s.check(s.ui.showsText(group, in: settings), "the group \(group)", got: "not there")
            }
            try s.check(
                s.ui.showsText("primrose.prod.exec", in: settings),
                "the tool primrose.prod.exec",
                got: "not there"
            )
            try s.check(
                connections.listings.statuses["prod-logs"] == nil,
                "SSH not asked",
                got: "\(connections.listings.statuses)"
            )
        }
        await s.shot("tools", of: settings)
        try await boundElsewhere(s, settings: settings)
        try await missingConnection(s, settings: settings)
    }

    /// A tool still on of a folder bound to another project than this automation's, which it may not reach: its group
    /// says whose it is, the automation stands with the reason, and turning it off lets it go on.
    private static func boundElsewhere(_ s: ScenarioContext, settings: NSWindow) async throws {
        let automations = s.app.store.automations
        let connections = s.app.store.connections
        let project = "/Users/dev/Projects/primrose"
        let reason = "failed: primrose.landing is bound to primrose"
        try await s.prepare("The automation, of shop, has primrose.landing.exec on; primrose is bound to primrose") {
            let shop = try await s.disk.makeGitRepository("shop")
            let entry = try s.found(automations.entry(slug: slug), "the automation’s row")
            var automation = try s.found(entry.automation, "the automation")
            automation.projectPath = PathKey.plain(shop)
            automation.tools.append("primrose.landing.exec")
            _ = try await automations.edit(slug, shown: entry.hash, edits: [.settings(automation)])
            _ = try await connections.bind(
                folder: "primrose",
                to: ConnectionBinding(projects: [project]),
                notifying: false
            )
        }
        try await s.step("Look at the automation's status") {
        } expect: {
            let automation = automations.entry(slug: slug)?.automation
            let why = automation.flatMap(connections.stopReason(of:)) ?? "none"
            try s.check(s.ui.showsText(reason, in: settings), "“\(reason)”", got: "not said, the reason \(why)")
        }
        try await s.step("Scroll Tools down to the connections in folders") {
            // The tab's list is the smallest scroll view around Built-in's box.
            let box = try s.ui.accessibleSwitch("Built-in", in: settings)
            let frame = try s.found(box.object.accessibilityFrame?(), "the frame of Built-in")
            let point = settings.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let list = s.ui.views(in: settings).compactMap { $0 as? NSScrollView }
                .filter { scroll in
                    let document = scroll.documentView?.frame.height ?? 0
                    return scroll.convert(scroll.bounds, to: nil).contains(point) && document > scroll.bounds.height
                }
                .min { $0.bounds.height < $1.bounds.height }
            // Of a project, the tab lists only its project's connections, which may all be in sight.
            guard let scroll = list else { return }
            let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: 2000), in: settings)
        } expect: {
            let group = try s.ui.accessibleSwitch("primrose.landing", in: settings)
            try ScenarioCheckFailure.requireEqual(group.name, "primrose.landing, primrose only", "the group’s words")
            try s.check(!s.ui.showsText("primrose.prod.exec", in: settings), "primrose.prod gone", got: "still there")
            let tool = try s.ui.accessibleSwitch("primrose.landing.exec", in: settings)
            try ScenarioCheckFailure.requireEqual(tool.isOn, true, "primrose.landing.exec")
        }
        await s.shot("tools-bound-elsewhere", of: settings)
        try await s.step("Click primrose.landing.exec") {
            try s.user.press(try s.ui.accessibleSwitch("primrose.landing.exec", in: settings))
        } expect: {
            let tools = try s.found(automations.entry(slug: slug)?.automation?.tools, "the automation’s tools")
            try s.check(!tools.contains("primrose.landing.exec"), "the tool off", got: "\(tools)")
            let group = try? s.ui.accessibleSwitch("primrose.landing", in: settings)
            try s.check(group == nil, "the group gone", got: "still there")
            try s.check(!s.ui.showsText(reason, in: settings), "the reason gone", got: "still said")
        }
        try await s.prepare("primrose is bound to nobody again, and the automation is of no project again") {
            _ = try await connections.bind(folder: "primrose", to: .none, notifying: false)
            let entry = try s.found(automations.entry(slug: slug), "the automation’s row")
            var automation = try s.found(entry.automation, "the automation")
            automation.projectPath = nil
            _ = try await automations.edit(slug, shown: entry.hash, edits: [.settings(automation)])
        }
    }

    /// Built-in over Drakkar in Tools: the commands the agent listed show as chips, × takes one out, a click on the
    /// box turns a list off and only off turns on any command, the last × turns Commands off.
    private static func builtInTools(_ s: ScenarioContext, settings: NSWindow) async throws {
        let automations = s.app.store.automations
        let anyNote =
            "Runs any command; it reads only this automation's folder and the project, and writes only to data/."
        let onlyNote =
            "Read-only commands like ls, cat and grep also run, only inside this automation’s folders and its project."
        func isCommand(_ name: String) -> Bool {
            switch AutomationToolName(name) {
            case .anyCommand?, .command?: true
            default: false
            }
        }
        func tools() throws(ScenarioCheckFailure) -> [String] {
            try s.found(automations.entry(slug: slug)?.automation?.tools, "the automation’s tools")
        }
        func agentLists(_ commands: [String]) async throws {
            let entry = try s.found(automations.entry(slug: slug), "the automation’s row")
            var automation = try s.found(entry.automation, "the automation")
            let listed = commands.map { AutomationToolName.command($0).name }
            automation.tools = automation.tools.filter { !isCommand($0) } + listed
            _ = try await automations.edit(slug, shown: entry.hash, edits: [.settings(automation)])
        }
        // The command names among the tools, and the Commands box on with any of them.
        func requireCommands(_ expected: [String]) throws(ScenarioCheckFailure) {
            try ScenarioCheckFailure.requireEqual(try tools().filter(isCommand), expected, "the commands turned on")
            let box = try s.ui.accessibleSwitch("Commands", in: settings)
            try ScenarioCheckFailure.requireEqual(box.isOn, !expected.isEmpty, "the Commands box")
        }

        try await s.prepare("The agent lists git log and git show as the commands it may run, and it is allowed") {
            try await agentLists(["git log", "git show"])
        }
        try await s.step("Look at Built-in in Tools") {
        } expect: {
            try requireCommands(["bash(git log)", "bash(git show)"])
            let group = try s.ui.accessibleSwitch("Built-in", in: settings)
            try ScenarioCheckFailure.requireEqual(group.value, "mixed", "the Built-in box, 1 of 4")
            for text in ["Only:", "git log", "git show", "Web search", "Web fetch", "Subagents"] {
                try s.check(s.ui.showsText(text, in: settings), "the text \(text)", got: "not there")
            }
            _ = try s.ui.accessibleButton("Remove git log", in: settings)
            try s.check(s.ui.showsText(onlyNote, in: settings), "the note under the list", got: "not there")
            // The list is the one row Commands.
            let rows = try tools().count { !isCommand($0) } + 1
            let tab = try s.found(s.ui.accessibleButtons("Tools", in: settings).last, "the section Tools")
            try ScenarioCheckFailure.requireEqual(tab.name, "Tools, \(rows)", "the section Tools")
        }
        await s.shot("tools-commands", of: settings)

        try await s.step("Click × of git log") {
            try s.user.press(try s.ui.accessibleButton("Remove git log", in: settings))
        } expect: {
            try requireCommands(["bash(git show)"])
            try s.check(!s.ui.showsText("git log", in: settings), "git log gone", got: "still there")
        }

        try await s.step("Click the box of Commands") {
            try s.user.press(try s.ui.accessibleSwitch("Commands", in: settings))
        } expect: {
            try requireCommands([])
            try s.check(
                s.ui.showsText("Run commands on this Mac; they write only to data/", in: settings),
                "Commands off",
                got: "not there"
            )
        }

        try await s.step("Click the box of Commands again") {
            try s.user.press(try s.ui.accessibleSwitch("Commands", in: settings))
        } expect: {
            try requireCommands([AutomationToolName.anyCommandName])
            try s.check(s.ui.showsText("Any command on this Mac", in: settings), "any command", got: "not there")
            try s.check(s.ui.showsText(anyNote, in: settings), "the note under it", got: "not there")
        }
        await s.shot("tools-any-command", of: settings)

        try await s.prepare("The agent lists only git log") {
            try await agentLists(["git log"])
        }
        try await s.step("Wait for git log in Commands") {
        } expect: {
            _ = try s.ui.accessibleButton("Remove git log", in: settings)
        }
        try await s.step("Click × of git log, the last command") {
            try s.user.press(try s.ui.accessibleButton("Remove git log", in: settings))
        } expect: {
            try requireCommands([])
            let group = try s.ui.accessibleSwitch("Built-in", in: settings)
            try ScenarioCheckFailure.requireEqual(group.value, "off", "the Built-in box, 0 of 4")
            try s.check(!s.ui.showsText(anyNote, in: settings), "no note", got: "still there")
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

    /// With a project open, a run with a report opens that in the Inbox, or in Archive once it went there, and Settings
    /// stays; a run that went well takes an earlier failure to Archive quietly; a run with no report shows its own
    /// page, and Show output shows the page of one that has.
    private static func runsInInbox(_ s: ScenarioContext, settings: NSWindow) async throws {
        let inbox = s.app.store.inbox
        let repo = try await s.prepare("Make the repository billing on main") {
            try await s.disk.makeRepository("billing")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await clickAutomation(s, settings: settings)
        try await s.step("Click Runs") {
            try s.user.press(try s.found(s.ui.accessibleButtons("Runs", in: settings).last, "the section Runs"))
        } expect: {
            let tab = try s.found(s.ui.accessibleButtons("Runs", in: settings).last, "the section Runs")
            try s.check(tab.isSelected, "the section Runs", got: "another section")
        }

        let reported = try await runToEnd(s, settings: settings)
        let report = try await s.prepare("The run left a report in the Inbox") {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            let item = InboxItem(
                id: UUID(),
                automationID: reported.automationID,
                automationName: name,
                projectPath: PathKey.plain(repo),
                runID: reported.id,
                createdAt: Date(),
                title: reportTitle,
                body: "Two errors in the night's logs.",
                kind: .report(plan: [], startedTasks: [])
            )
            try folder.write(item)
            await inbox.reload()
            return item
        }

        try await s.step("Click the run with a report") {
            try s.user.press(try s.found(doneRows(in: settings, s: s).first, "the run's row"))
        } expect: {
            try ScenarioCheckFailure.requireEqual(inbox.selectedID, report.id, "the record selected")
            try ScenarioCheckFailure.requireEqual(inbox.view, .inbox, "the view")
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try s.check(!s.ui.labels(reportTitle, in: window).isEmpty, "its card", got: s.ui.summary(of: window))
            try s.check(settings.isVisible, "Settings still open", got: "closed")
            try s.check(s.ui.accessibleButtons("‹ Runs", in: settings).isEmpty, "the list, not a page", got: "a page")
        }
        await s.shot("run-report-inbox", of: window)
        await s.shot("run-report-settings", of: settings)

        try await s.prepare("The report goes to Archive and the Inbox closes") {
            _ = inbox.archive(report.id, confirmed: true)
            await inbox.writesEnded()
            project.viewState.closeInbox()
        }
        try await s.step("Wait for the Inbox to close") {
        } expect: {
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
            try ScenarioCheckFailure.requireEqual(inbox.view, .inbox, "the view")
        }
        try await s.step("Click the run with the report in Archive") {
            try s.user.press(try s.found(doneRows(in: settings, s: s).first, "the run's row"))
        } expect: {
            try ScenarioCheckFailure.requireEqual(inbox.selectedID, report.id, "the record selected")
            try ScenarioCheckFailure.requireEqual(inbox.view, .archive, "the view")
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try s.check(settings.isVisible, "Settings still open", got: "closed")
        }
        await s.shot("run-report-archive", of: window)

        try await s.prepare("The Inbox closes") { project.viewState.closeInbox() }
        try await failureGoesQuietly(s, settings: settings, repo: repo)
        try await s.step("Click the run with no report") {
            try s.user.press(try s.found(doneRows(in: settings, s: s).first, "the run's row"))
        } expect: {
            _ = try s.ui.accessibleButton("‹ Runs", in: settings)
            try s.check(s.ui.showsText("Fake claude: done.", in: settings), "the output", got: "no output")
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
        }
        await s.shot("run-no-report", of: settings)

        try await s.step("Click ‹ Runs") {
            try s.user.press(try s.ui.accessibleButton("‹ Runs", in: settings))
        } expect: {
            try s.check(doneRows(in: settings, s: s).count >= 2, "the list", got: s.ui.buttonSummary(in: settings))
        }

        try await s.step("Right-click the run with a report") {
            // Runs of one minute read the same: the newest stands first, and this one is under it.
            let areas = s.ui.views(in: settings).compactMap { $0 as? FlowRowMenuView }
                .filter { $0.label.hasPrefix("Menu for run ") }
                .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
            try s.check(areas.count >= 2, "two runs' menus", got: "\(areas.count)")
            try s.user.showMenu(of: areas[1])
        } expect: {
            _ = try s.ui.accessibleButton("Show output", in: settings)
        }

        try await s.step("Choose Show output") {
            try s.user.press(try s.ui.accessibleButton("Show output", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("‹ Runs", in: settings)
            try s.check(s.ui.showsText("Fake claude: done.", in: settings), "the output", got: "no output")
            try s.check(!project.viewState.isInboxOpen, "the Inbox closed", got: "open")
        }
        await s.shot("run-output", of: settings)
    }

    /// A failure of an earlier run goes to Archive by itself once a run of its automation went well, with no notice:
    /// the good run answered it.
    private static func failureGoesQuietly(_ s: ScenarioContext, settings: NSWindow, repo: URL) async throws {
        let inbox = s.app.store.inbox
        let automations = s.app.store.automations
        let id = try s.found(automations.entry(slug: slug)?.automation?.id, "its id")
        func notices(of failure: UUID) -> Set<UUID> {
            let center = s.app.store.noticeCenter
            let all = center.stacks.values.flatMap { $0 } + center.history
            return Set(
                all.filter { notice in
                    switch notice.content {
                    case .automation(.inboxItem(let item, _, _, _)), .automation(.archived(let item, _, _)):
                        item == failure
                    default: false
                    }
                }
                .map(\.id)
            )
        }
        let (failure, told) = try await s.prepare("An earlier run of \(name) failed: its failure is in the Inbox") {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            let item = InboxItem(
                id: UUID(),
                automationID: id,
                automationName: name,
                projectPath: PathKey.plain(repo),
                runID: UUID(),
                createdAt: Date().addingTimeInterval(-60),
                title: "Run failed",
                kind: .failure(reason: "The agent exited with code 1.", lastOutput: nil)
            )
            try folder.write(item)
            await inbox.reload()
            return (item, notices(of: item.id))
        }
        try await s.step("The failure waits in the Inbox, unread") {
        } expect: {
            let item = try s.found(inbox.item(failure.id), "the failure")
            try s.check(item.archivedAt == nil, "the failure in the Inbox", got: "in Archive")
            try ScenarioCheckFailure.requireEqual(inbox.railDot?.status, .error, "the Inbox's dot")
        }
        _ = try await runToEnd(s, settings: settings)
        try await s.step("The run went well: the failure is in Archive, with no notice of it") {
        } expect: {
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            try s.check(folder.item(failure.id)?.archivedAt != nil, "the failure archived on disk", got: "not")
            try s.check(inbox.item(failure.id)?.archivedAt != nil, "the failure in Archive", got: "in the Inbox")
            try s.check(inbox.railDot == nil, "no dot on the Inbox", got: "\(String(describing: inbox.railDot))")
            try ScenarioCheckFailure.requireEqual(notices(of: failure.id), told, "the notices of the failure")
        }
    }

    /// Run now until the run ends, its row first in the list; returns the run.
    private static func runToEnd(_ s: ScenarioContext, settings: NSWindow) async throws -> AutomationRun {
        let automations = s.app.store.automations
        let id = try s.found(automations.entry(slug: slug)?.automation?.id, "its id")
        // A run's record keeps its start to the second: one in the same second as the last may sort under it.
        try await s.prepare("A new second starts") { try await Task.sleep(for: .seconds(1)) }
        let before = await automations.runs(of: id).count
        var ended: AutomationRun?
        try await s.step("Click Run now", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Run now", in: settings))
        } expect: {
            let runs = await automations.runs(of: id)
            try ScenarioCheckFailure.requireEqual(runs.count, before + 1, "the runs")
            try ScenarioCheckFailure.requireEqual(runs.first?.status, .done, "the last run’s status")
            _ = try s.ui.accessibleButton("Run now", in: settings)
            try ScenarioCheckFailure.requireEqual(
                doneRows(in: settings, s: s).count,
                runs.filter { $0.status == .done }.count,
                "the rows of runs done"
            )
            ended = runs.first
        }
        return try s.found(ended, "the run")
    }

    /// The rows of the runs that ended well, the newest first.
    private static func doneRows(in window: NSWindow, s: ScenarioContext) -> [AccessibleElement] {
        s.ui.accessibleElements(in: window).filter { $0.role == .button && $0.name.contains(", done") }
    }
}
#endif
