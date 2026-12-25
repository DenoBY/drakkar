#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Settings › Flows on the tree: Allow a check that runs a command, and one whose command is taller than the window
/// with the tree, its name, its text and footer in sight, move it into a set, delete the set
/// from its right-click menu and Undo; a skill's row shows its form alone and a file its text alone; edit a file of a
/// skill and delete it with Undo; New file from a skill's menu, whose name stays in the tree with the reason on a taken
/// one, and from a folder's; a folder collapses with its file still shown; the arrows and ↵ in the tree; an earlier version from a file's History;
/// the border above a line's text, its height the same for every line until a double click; ⌥⌘P through a rule's
/// Markdown modes, no switch on a check; a check with `block: once` says why it does not run until Block once is cleared;
/// Add to of a set's menu, a submenu without Set, puts a rule into the set, and
/// the Add button, with the set selected, at the top level; New flow, with no dialog, whose Projects… says a project
/// adds it to Default.
///
/// A set's lines live in `flows/<flow>/<set>/`, the others at the root of the flow's folder; the
/// approval is kept in `flow-approvals.json`, apart from the files, so moving a line between
/// folders neither allows nor withdraws it (skill `architecture`, `claude-code.md`, Flows). A deleted
/// file of a skill goes to the Trash, the scenario's own under its root.
enum FlowSetsScenario {
    static let slug = "strict"
    static let flowName = "Strict review"
    static let setName = "Review"
    static let setID = "review"
    static let check = "run-tests"
    static let checkTitle = "Run tests"
    static let longCheck = "lint-comments"
    static let longCheckTitle = "Lint comments"
    /// Far taller than the window, with lines that wrap.
    static let longCommand = (1...200).map { step in
        step.isMultiple(of: 20)
            ? "echo 'step \(step): " + String(repeating: "a line long enough to wrap in the box ", count: 6) + "'"
            : "echo 'step \(step)'"
    }.joined(separator: "\n")
    static let rule = "keep-tidy"
    static let ruleTitle = "Keep tidy"
    static let ruleText = "Remove what you no longer use."
    static let skill = "notes"
    static let skillFile = "template.md"
    static let skillFolder = "references"
    static let folderFile = "references/format.md"
    static let folderFileText = "# Format\n"
    static let newFolderFile = "references/guide.md"
    static let typed = "Shipped:"
    /// The titles of the Undo notices in the Settings window's stack.
    static let setDeleted = "Deleted the set “\(setName)”; its lines stay"
    static let fileDeleted = "Deleted \(skillFile)"
    static let takenReason = "the skill already has \(skillFile)"
    static let freeName = "draft.md"
    static let edgeDrag: CGFloat = 30

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Flows/",
            "Sources/DrakkarModel/MCP/FlowMCPTools.swift",
            "Sources/DrakkarModel/MCP/FlowToolArguments.swift",
            "Sources/DrakkarModel/Text/",
            "Sources/DrakkarUI/Settings/SettingsWindowController.swift",
            "Sources/DrakkarUI/Settings/SettingsModel.swift",
            "Sources/DrakkarUI/Settings/SettingsModel+FlowDialogs.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowsPage.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowsActions.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowTree.swift",
            "Sources/DrakkarUI/Settings/SettingsTreeNameRow.swift",
            "Sources/DrakkarUI/Settings/SettingsTreeKeys.swift",
            "Sources/DrakkarState/TreeNavigation.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowParts.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowProperties.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowEditor.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowPreview.swift",
            "Sources/Drakkar/Debug/Scenarios/SettingsEditorProbes.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowSplit.swift",
            "Sources/DrakkarUI/Components/DividerHandle.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowSets.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowLine.swift",
            "Sources/DrakkarUI/Settings/SettingsAllowBox.swift",
            "Sources/DrakkarState/App/AllowRow.swift",
            "Sources/DrakkarUI/Settings/FlowsDialogs.swift",
            "Sources/DrakkarUI/Settings/SettingsPages.swift",
            "Sources/DrakkarUI/Settings/SettingsControls.swift",
            "Sources/DrakkarUI/Settings/SettingsMenu.swift",
            "Sources/DrakkarState/Flows/",
            "Sources/DrakkarServices/Flows/",
            "Sources/DrakkarUI/Welcome/",
        ).adding(Scenarios.notices),
        summary: "Settings › Flows: Allow a check, one with a command taller than the window, move it into the set "
            + "Review, delete the set and Undo; "
            + "a skill's form and its files; edit a file, delete it and Undo; files move, the Allow stays; New file "
            + "with a taken name and in a folder; a folder collapses; the arrows and ↵; a file's History; the border above a line's "
            + "text; ⌥⌘P through a rule's Markdown modes, no switch on a check; Block once cleared from a check that has it; "
            + "Add to of a set's menu adds into the set, "
            + "+ Add at the top level with the set selected; New flow, adding to Default"
    ) { s in
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        let folder = support.appending(path: "flows/\(slug)", directoryHint: .isDirectory)
        try await s.prepare(
            "Write the flow Strict review: the set Review with a rule, a check that runs swift test, a skill with a file"
        ) {
            try writeFlow(in: folder)
        }
        let flows = s.app.store.flows
        let settings = try await openFlows(s)

        try await s.step("Click the flow select") {
            try s.user.press(try s.ui.accessibleButton("Flow", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(flowName, in: settings)
        }

        try await s.step("Choose \(flowName)") {
            try s.user.press(try s.ui.accessibleButton(flowName, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(setName, in: settings)
            try s.check(
                flows.isAwaitingApproval(check, in: slug),
                "\(checkTitle) waiting for Allow",
                got: "not waiting"
            )
            try s.check(
                s.ui.showsText("waits for Allow", in: settings),
                "“waits for Allow” under it in the tree",
                got: s.ui.buttonSummary(in: settings)
            )
        }

        try await allowLongCommand(s, settings: settings)

        try await s.step("Click \(checkTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(checkTitle, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Allow", in: settings)
            // The command under Added, and when it runs under the group.
            let box = s.ui.texts(after: "Added", count: 2, in: settings)
            try ScenarioCheckFailure.requireEqual(box.first, "swift test", "the command under Added")
            try s.check(
                box.last?.hasPrefix("Runs ") == true,
                "when it runs under it",
                got: box.joined(separator: " | ")
            )
        }
        await s.shot("waiting", of: settings)

        var allowed: String?
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) allowed", got: "still waiting")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
            try s.check(
                !s.ui.showsText("waits for Allow", in: settings),
                "nothing waits in the tree",
                got: "a row waits"
            )
            allowed = try requireApproval(of: try line(check, flows: flows), support: support, s: s)
            try requireFile(folder.appending(path: "\(check).md"), s: s)
            let field = try s.ui.accessibleButton("Set", in: settings)
            try s.check(field.value == "None", "Set: None", got: field.value ?? "")
        }
        let approval = try s.found(allowed, "the approval key of \(checkTitle)")

        try await s.step("Click the Set field") {
            try s.user.press(try s.ui.accessibleButton("Set", in: settings))
        } expect: {
            // The list holds None and the flow's sets; the set's row in the tree reads Review too.
            try s.check(s.ui.accessibleButtons(setName, in: settings).count >= 2, "\(setName) in the list", got: "")
        }

        try await s.step("Choose \(setName)") {
            let choices = s.ui.accessibleButtons(setName, in: settings)
            try s.user.press(try s.found(choices.last, "\(setName) in the list"))
        } expect: {
            let moved = try line(check, flows: flows)
            try ScenarioCheckFailure.requireEqual(moved.set, setID, "the set of \(checkTitle)")
            try requireFile(folder.appending(path: "\(setID)/\(check).md"), s: s)
            try requireNoFile(folder.appending(path: "\(check).md"), s: s)
            try ScenarioCheckFailure.requireEqual(
                try requireApproval(of: moved, support: support, s: s),
                approval,
                "the approval of the moved line"
            )
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) still allowed", got: "waiting again")
            let field = try s.ui.accessibleButton("Set", in: settings)
            try s.check(field.value == setName, "the selected line's Set: \(setName)", got: field.value ?? "")
            _ = try s.ui.accessibleButton(checkTitle, in: settings)
        }
        await s.shot("in-set", of: settings)

        try await s.step("Right-click \(setName) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(setName)", in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("Add to \(setName)", in: settings)
            _ = try s.ui.accessibleButton("Delete set", in: settings)
            _ = try s.ui.accessibleButton("Delete set and its lines…", in: settings)
        }

        try await s.step("Choose Delete set") {
            try s.user.press(try s.ui.accessibleButton("Delete set", in: settings))
        } expect: {
            let flow = try strictFlow(flows)
            try s.check(flow.sets.isEmpty, "no set left", got: flow.sets.map(\.name).joined(separator: ", "))
            for id in [check, rule] {
                let kept = try line(id, flows: flows)
                try s.check(kept.set == nil, "\(id) kept, in no set", got: kept.set ?? "")
                try requireFile(folder.appending(path: "\(id).md"), s: s)
            }
            try requireNoFile(folder.appending(path: setID, directoryHint: .isDirectory), s: s)
            try ScenarioCheckFailure.requireEqual(
                try requireApproval(of: try line(check, flows: flows), support: support, s: s),
                approval,
                "the approval of the line the set left"
            )
            let notice = try s.notice(setDeleted, saying: "Settings › Flows", in: settings)
            _ = try s.ui.button("Undo", in: settings, inside: notice)
        }
        await s.shot("set-deleted", of: settings)

        try await s.step("Click Undo") {
            let notice = try s.notice(setDeleted, in: settings)
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            let flow = try strictFlow(flows)
            try ScenarioCheckFailure.requireEqual(flow.sets.map(\.id), [setID], "the sets")
            for id in [check, rule] {
                try ScenarioCheckFailure.requireEqual(try line(id, flows: flows).set, setID, "the set of \(id)")
                try requireFile(folder.appending(path: "\(setID)/\(id).md"), s: s)
            }
            try ScenarioCheckFailure.requireEqual(
                try requireApproval(of: try line(check, flows: flows), support: support, s: s),
                approval,
                "the approval after Undo"
            )
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) still allowed", got: "waiting again")
            try s.check((try? s.notice(setDeleted, in: settings)) == nil, "the notice gone", got: "still there")
        }

        try await editAndDeleteFile(s, settings: settings, folder: folder)
        try await nameNewFile(s, settings: settings, folder: folder)
        try await nameFileInFolder(s, settings: settings, folder: folder)
        try await collapseFolder(s, settings: settings)
        try await walkTreeByKeys(s, settings: settings)
        try await bringBackVersion(s, settings: settings, folder: folder)
        try await dragBorder(s, settings: settings)
        try await previewRule(s, settings: settings)
        try await blockOnce(s, settings: settings, folder: folder)
        try await addIntoSet(s, settings: settings)
        try await addAtTop(s, settings: settings)
        try await newFlow(s, settings: settings)
    }

    /// Opens Settings › Flows from the Welcome window with ⌘,.
    private static func openFlows(_ s: ScenarioContext) async throws -> NSWindow {
        var start: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            start = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let welcome = try s.found(start, "the Welcome window")
        // The page is SwiftUI: its buttons are pressed through the accessibility tree, as VoiceOver does.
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
        try await s.step("Click Flows") {
            try s.user.press(try s.ui.accessibleButton("Flows", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Flow", in: settings)
        }
        return settings
    }

    /// A check whose command is taller than the window: its Allow box scrolls the command inside, and the tree, the
    /// name, Allow, the text and the footer all stay in the window.
    private static func allowLongCommand(_ s: ScenarioContext, settings: NSWindow) async throws {
        let flows = s.app.store.flows
        try await s.step("Click \(longCheckTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(longCheckTitle, in: settings))
        } expect: {
            try s.requireRow(longCheckTitle, isLit: true, in: settings)
            let box = s.ui.texts(after: "Added", count: 1, in: settings)
            try ScenarioCheckFailure.requireEqual(box.first, longCommand, "the whole command under Added")
        }
        await s.shot("waiting-long", of: settings)

        try await s.step("Look at the tree and the pane") {
        } expect: {
            for name in [checkTitle, longCheckTitle, "Allow", "History", "Delete"] {
                try requireInWindow(try s.ui.accessibleButton(name, in: settings), settings: settings, s: s)
            }
            let name = s.ui.accessibleElements(in: settings).first { $0.name == "Name" }
            try requireInWindow(try s.found(name, "the field Name"), settings: settings, s: s)
            let editor = try codeEditor(in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, longCommand, "the editor's text")
            let scroll = try s.found(editor.enclosingScrollView, "the editor's scroll view")
            try s.check(UIProbe.isOnScreen(scroll), "the editor on screen", got: "\(scroll.visibleRect)")
            try requireInWindow(scroll, settings: settings, s: s)
        }

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            let waits = flows.isAwaitingApproval(longCheck, in: slug)
            try s.check(!waits, "\(longCheckTitle) allowed", got: "still waiting")
        }
    }

    /// Fails unless all of `element` is inside the content of `settings`.
    private static func requireInWindow(
        _ element: AccessibleElement,
        settings: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let frame = try s.found(element.object.accessibilityFrame?(), "where \(element.description) is")
        let content = settings.convertToScreen(settings.contentLayoutRect).insetBy(dx: -0.5, dy: -0.5)
        try s.check(content.contains(frame), "\(element.description) in the window \(content)", got: "\(frame)")
    }

    /// Fails unless all of `view` is inside the content of `settings`.
    private static func requireInWindow(_ view: NSView, settings: NSWindow, s: ScenarioContext) throws {
        let frame = view.convert(view.bounds, to: nil)
        let content = settings.contentLayoutRect.insetBy(dx: -0.5, dy: -0.5)
        try s.check(content.contains(frame), "\(UIProbe.name(of: view)) in the window \(content)", got: "\(frame)")
    }

    /// Shows the skill's form, opens its file, types into it, deletes it from its row's menu and brings it back.
    private static func editAndDeleteFile(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let flows = s.app.store.flows
        let file = folder.appending(path: "\(skill)/\(skillFile)")
        try await s.step("Click Notes in the tree") {
            try s.user.press(try s.ui.accessibleButton("Notes", in: settings))
        } expect: {
            try requireSkillForm(in: settings, s: s)
        }

        try await s.step("Click the chevron of Notes") {
            try s.user.press(try s.treeChevron(ofRow: "Notes", in: settings))
        } expect: {
            for row in [FlowFile.skillFileName, skillFolder, folderFile, skillFile] {
                _ = try s.ui.accessibleButton(row, in: settings)
            }
            try s.requireRow("Notes", isLit: true, in: settings)
            try requireSkillForm(in: settings, s: s)
        }
        await s.shot("skill-form", of: settings)

        try await s.step("Click \(skillFile) in the tree") {
            try s.user.press(try s.ui.accessibleButton(skillFile, in: settings))
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, templateText, "the editor's text")
            try s.requireRow(skillFile, isLit: true, in: settings)
            for gone in ["Set", "History", "Delete"] {
                try s.check(s.ui.accessibleButtons(gone, in: settings).isEmpty, "no \(gone) over a file", got: "there")
            }
        }
        await s.shot("skill-file", of: settings)

        try await s.step("Click into the editor and type “\(typed)”") {
            let editor = try codeEditor(in: settings, s: s)
            // What a click at the start of the first line does: a press sent straight to a text view
            // of a window that is not key neither focuses it nor moves the caret.
            settings.makeFirstResponder(editor)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            s.user.type(typed, in: settings)
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.hasPrefix(typed), "“\(typed)” in the editor", got: editor.string)
        }

        try await s.step("Click SKILL.md in the tree") {
            try s.user.press(try s.ui.accessibleButton(FlowFile.skillFileName, in: settings))
        } expect: {
            let text = try String(contentsOf: file, encoding: .utf8)
            try s.check(text.hasPrefix(typed), "\(skillFile) saved with “\(typed)”", got: text)
            try s.check(!flows.isAwaitingApproval(skill, in: slug), "the skill not waiting", got: "waiting")
        }

        try await s.step("Right-click \(skillFile) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(skillFile)", in: settings, s: s))
        } expect: {
            for item in ["New file", "Rename", "History", "Delete"] {
                _ = try s.ui.accessibleButton(item, in: settings)
            }
        }

        try await s.step("Choose Delete") {
            try s.user.press(try s.ui.accessibleButton("Delete", in: settings))
        } expect: {
            try requireNoFile(file, s: s)
            let trash = s.root.url.appending(path: "Trash", directoryHint: .isDirectory)
            let trashed =
                (try? FileManager.default.contentsOfDirectory(atPath: trash.path(percentEncoded: false))) ?? []
            try s.check(
                trashed.contains { $0.hasSuffix("-" + skillFile) },
                "\(skillFile) in the scenario's Trash",
                got: trashed.joined(separator: ", ")
            )
            let notice = try s.notice(fileDeleted, saying: "Settings › Flows · Moved to the Trash.", in: settings)
            _ = try s.ui.button("Undo", in: settings, inside: notice)
            try s.requireNoRow(skillFile, in: settings)
            try requireSkillForm(in: settings, s: s)
            try s.requireRow("Notes", isLit: true, in: settings)
        }
        await s.shot("file-deleted", of: settings)

        try await s.step("Click Undo") {
            let notice = try s.notice(fileDeleted, in: settings)
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            let text = try String(contentsOf: file, encoding: .utf8)
            try s.check(text.hasPrefix(typed), "\(skillFile) back as it was edited", got: text)
            try s.check(!flows.isAwaitingApproval(skill, in: slug), "the skill not waiting", got: "waiting")
            _ = try s.ui.accessibleButton(skillFile, in: settings)
        }

        try await s.step("Click \(skillFile) in the tree") {
            try s.user.press(try s.ui.accessibleButton(skillFile, in: settings))
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.hasPrefix(typed), "\(skillFile) as it was edited", got: editor.string)
        }
        await s.shot("file-back", of: settings)

        try await s.step("Press ⌫") {
            // The Delete key types U+007F.
            try s.user.press("\u{7f}", [], in: settings)
        } expect: {
            try requireNoFile(file, s: s)
            let notice = try s.notice(fileDeleted, in: settings)
            _ = try s.ui.button("Undo", in: settings, inside: notice)
        }

        try await s.step("Click Undo") {
            let notice = try s.notice(fileDeleted, in: settings)
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            try requireFile(file, s: s)
        }
    }

    /// New file from the skill's menu: a taken name stays in the tree with the reason, typing takes the reason off, a
    /// free name creates the file and opens it.
    private static func nameNewFile(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let flows = s.app.store.flows
        let hint = "↵ create · Esc cancel"
        try await s.step("Right-click Notes in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for Notes", in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("New file", in: settings)
        }

        try await s.step("Choose New file") {
            try s.user.press(try s.ui.accessibleButton("New file", in: settings))
        } expect: {
            try s.check(s.ui.showsText(hint, in: settings), "“\(hint)” in the tree", got: "no such hint")
            try requireNameField(in: settings, s: s)
        }

        // The window of a scenario's app, which is not the active one, takes no focus from the page.
        try await s.step("Click the name") {
            try s.user.focus(try nameTextField(in: settings, s: s))
        } expect: {
            let field = try nameTextField(in: settings, s: s)
            try s.check(field.currentEditor() != nil, "the name focused", got: s.ui.focus(in: settings))
        }

        try await s.step("Type \(skillFile) and press ↵") {
            s.user.type(skillFile + "\n", in: settings)
        } expect: {
            try s.check(s.ui.showsText(takenReason, in: settings), "“\(takenReason)”", got: "no reason")
            try s.check(s.ui.showsText(hint, in: settings), "the hint still there", got: "no hint")
            try requireNameField(in: settings, s: s)
            let name = try s.found(s.ui.accessibleElements(in: settings).first { $0.name == nameField }, "the field")
            try ScenarioCheckFailure.requireEqual(name.value, skillFile, "the name typed")
        }
        await s.shot("file-name-taken", of: settings)

        // ↵ leaves the refused name selected, so typing replaces it.
        try await s.step("Type \(freeName)") {
            s.user.type(freeName, in: settings)
        } expect: {
            try s.check(!s.ui.showsText(takenReason, in: settings), "the reason gone", got: "still there")
            let name = try s.found(s.ui.accessibleElements(in: settings).first { $0.name == nameField }, "the field")
            try ScenarioCheckFailure.requireEqual(name.value, freeName, "the name typed")
        }

        let created = folder.appending(path: "\(skill)/\(freeName)")
        try await s.step("Press ↵") {
            s.user.type("\n", in: settings)
        } expect: {
            try requireFile(created, s: s)
            try s.check(!s.ui.showsText(hint, in: settings), "the hint gone", got: "still there")
            try s.requireRow(freeName, isLit: true, in: settings)
            try s.check(!flows.isAwaitingApproval(skill, in: slug), "the skill not waiting", got: "waiting")
        }
    }

    /// New file from a folder's menu: the name is typed from that folder, and the file opens in it.
    private static func nameFileInFolder(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let hint = "↵ create · Esc cancel"
        try await s.step("Right-click \(skillFolder) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(skillFolder)", in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("New file", in: settings)
            _ = try s.ui.accessibleButton("Reveal in Finder", in: settings)
            try s.check(s.ui.accessibleButtons("Delete", in: settings).isEmpty, "no Delete of a folder", got: "there")
        }

        try await s.step("Choose New file") {
            try s.user.press(try s.ui.accessibleButton("New file", in: settings))
        } expect: {
            try s.check(s.ui.showsText(hint, in: settings), "“\(hint)” in the tree", got: "no such hint")
            try requireNameField(in: settings, s: s)
        }
        await s.shot("file-name-in-folder", of: settings)

        try await s.step("Click the name") {
            try s.user.focus(try nameTextField(in: settings, s: s))
        } expect: {
            let field = try nameTextField(in: settings, s: s)
            try s.check(field.currentEditor() != nil, "the name focused", got: s.ui.focus(in: settings))
        }

        try await s.step("Type the name without its folder and press ↵") {
            s.user.type("guide.md\n", in: settings)
        } expect: {
            try requireFile(folder.appending(path: "\(skill)/\(newFolderFile)"), s: s)
            try s.requireRow(newFolderFile, isLit: true, in: settings)
        }
    }

    /// A click on a folder only shows or hides what it holds: the file stays shown, the light on the folder for it.
    private static func collapseFolder(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(folderFile) in the tree") {
            try s.user.press(try s.ui.accessibleButton(folderFile, in: settings))
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, folderFileText, "the editor's text")
        }

        try await s.step("Click the folder \(skillFolder)") {
            try s.user.press(try s.ui.accessibleButton(skillFolder, in: settings))
        } expect: {
            try s.requireNoRow(folderFile, in: settings)
            try s.requireRow(skillFolder, isLit: true, in: settings)
            let editor = try codeEditor(in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, folderFileText, "the file still shown")
        }
        await s.shot("folder-collapsed", of: settings)

        try await s.step("Click the folder \(skillFolder) again") {
            try s.user.press(try s.ui.accessibleButton(skillFolder, in: settings))
        } expect: {
            try s.requireRow(folderFile, isLit: true, in: settings)
            try s.requireRow(skillFolder, isLit: false, in: settings)
        }
    }

    /// The arrows go along the rows and show what they reach; a folder only takes the light, and ↵ folds it.
    private static func walkTreeByKeys(_ s: ScenarioContext, settings: NSWindow) async throws {
        func requireEditor(_ text: String) throws {
            let editor = try codeEditor(in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(editor.string, text, "the editor's text")
        }

        try await s.step("Press ↑ on \(folderFile)") {
            s.user.postKey(String(Arrow.up), [], in: settings)
        } expect: {
            try s.requireRow(skillFolder, isLit: true, in: settings)
            try s.requireRow(folderFile, isLit: false, in: settings)
            try requireEditor(folderFileText)
        }

        try await s.step("Press ↵ on the folder \(skillFolder)") {
            s.user.postKey("\r", [], in: settings)
        } expect: {
            try s.requireNoRow(folderFile, in: settings)
            try s.requireRow(skillFolder, isLit: true, in: settings)
            try requireEditor(folderFileText)
        }

        try await s.step("Press → and → to \(folderFile)") {
            s.user.postKey(String(Arrow.right), [], in: settings)
            s.user.postKey(String(Arrow.right), [], in: settings)
        } expect: {
            try s.requireRow(folderFile, isLit: true, in: settings)
            try s.requireRow(skillFolder, isLit: false, in: settings)
        }

        try await s.step("Press ↑ ↑ ↑ to Notes") {
            for _ in 0..<3 { s.user.postKey(String(Arrow.up), [], in: settings) }
        } expect: {
            try s.requireRow("Notes", isLit: true, in: settings)
            try requireSkillForm(in: settings, s: s)
        }

        try await s.step("Press ← on Notes") {
            s.user.postKey(String(Arrow.left), [], in: settings)
        } expect: {
            try s.requireNoRow(FlowFile.skillFileName, in: settings)
            try s.requireRow("Notes", isLit: true, in: settings)
        }

        try await s.step("Press ↵ on Notes") {
            s.user.postKey("\r", [], in: settings)
        } expect: {
            _ = try s.ui.accessibleButton(FlowFile.skillFileName, in: settings)
            try s.requireRow("Notes", isLit: true, in: settings)
        }

        try await s.step("Click \(folderFile) in the tree") {
            try s.user.press(try s.ui.accessibleButton(folderFile, in: settings))
        } expect: {
            try s.requireRow(folderFile, isLit: true, in: settings)
        }
    }

    /// `History` in a file's menu lists what it read before, and the earlier text comes back in the file and the
    /// editor.
    private static func bringBackVersion(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let file = folder.appending(path: "\(skill)/\(skillFile)")
        // A menu's head is written in capitals.
        let versionsHead = "EARLIER VERSIONS"
        try await s.step("Right-click \(skillFile) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(skillFile)", in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("History", in: settings)
        }

        try await s.step("Choose History") {
            try s.user.press(try s.ui.accessibleButton("History", in: settings))
        } expect: {
            _ = try s.found(s.ui.accessibleElements(in: settings).first { $0.name == versionsHead }, versionsHead)
            _ = try await newestVersion(in: settings, s: s)
            try s.check(s.ui.accessibleButtons("No earlier versions", in: settings).isEmpty, "a version", got: "none")
        }
        await s.shot("file-history", of: settings)

        try await s.step("Choose the earlier version") {
            try s.user.press(try await newestVersion(in: settings, s: s))
        } expect: {
            let text = try String(contentsOf: file, encoding: .utf8)
            try ScenarioCheckFailure.requireEqual(text, templateText, "the file")
            try ScenarioCheckFailure.requireEqual(try codeEditor(in: settings, s: s).string, templateText, "the editor")
        }
    }

    /// The newest version in the menu of History, by the date it reads: in reading order the menu's items need not
    /// follow its head.
    private static func newestVersion(
        in window: NSWindow,
        s: ScenarioContext
    ) async throws(ScenarioCheckFailure) -> AccessibleElement {
        let versions = await s.app.store.flows.history(ofFile: skillFile, line: skill, in: slug)
        let date = try s.found(versions.first?.date, "a version of \(skillFile)")
        let name = date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        return try s.ui.accessibleButton(name, in: window)
    }

    /// The border above a line's text: a drag holds for other lines, a double click puts it back, and a list of the
    /// fields still opens whole over it.
    ///
    /// The head of a line is as tall for each line, so nothing under it moves later.
    private static func dragBorder(_ s: ScenarioContext, settings: NSWindow) async throws {
        var ruleHead: CGFloat = 0
        try await s.step("Click \(ruleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(ruleTitle, in: settings))
        } expect: {
            try s.requireRow(ruleTitle, isLit: true, in: settings)
            ruleHead = try aboutTop(in: settings, s: s)
        }

        try await s.step("Click \(checkTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(checkTitle, in: settings))
        } expect: {
            _ = try edge(in: settings, s: s)
            let head = try aboutTop(in: settings, s: s)
            try s.check(abs(head - ruleHead) < 1, "About at \(ruleHead), as for \(ruleTitle)", got: "\(head)")
        }
        let start = try edge(in: settings, s: s).y

        try await s.step("Drag the border above the text \(Int(edgeDrag)) up") {
            try s.user.drag(
                at: try edge(in: settings, s: s),
                by: NSSize(width: 0, height: -edgeDrag),
                in: settings
            )
        } expect: {
            try requireBorder(at: start + edgeDrag, in: settings, s: s)
        }
        await s.shot("border-dragged", of: settings)

        try await s.step("Click \(ruleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(ruleTitle, in: settings))
        } expect: {
            try s.requireRow(ruleTitle, isLit: true, in: settings)
            try requireBorder(at: start + edgeDrag, in: settings, s: s)
        }

        try await s.step("Click \(checkTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(checkTitle, in: settings))
        } expect: {
            try s.requireRow(checkTitle, isLit: true, in: settings)
            try requireBorder(at: start + edgeDrag, in: settings, s: s)
        }

        try await s.step("Double-click the border") {
            try s.user.doubleClick(at: try edge(in: settings, s: s), in: settings)
        } expect: {
            try requireBorder(at: start, in: settings, s: s)
        }

        try await s.step("Click the Set field") {
            try s.user.press(try s.ui.accessibleButton("Set", in: settings))
        } expect: {
            _ = try s.found(s.ui.accessibleButtons("None", in: settings).last, "None in the list")
        }
        await s.shot("set-list", of: settings)

        try await s.step("Choose \(setName), where it is") {
            try s.user.press(try s.found(s.ui.accessibleButtons(setName, in: settings).last, "\(setName) in the list"))
        } expect: {
            let field = try s.ui.accessibleButton("Set", in: settings)
            try s.check(field.value == setName, "Set: \(setName)", got: field.value ?? "")
            try s.check(s.ui.accessibleButtons("None", in: settings).isEmpty, "the list closed", got: "still open")
        }
    }

    /// ⌥⌘P takes a rule through its modes with the keyboard out of the editor; the check next to it shows no switch.
    private static func previewRule(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(ruleTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(ruleTitle, in: settings))
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.contains(ruleText), "the rule's text", got: editor.string)
            try s.requireMarkdownMode(.editor, in: settings)
            try s.check(settings.firstResponder !== editor, "the keyboard not in the editor", got: "in the editor")
        }

        for mode in [MarkdownViewMode.split, .preview] {
            try await s.step("Press ⌥⌘P for \(mode.rawValue.capitalized)", within: .seconds(30)) {
                try s.user.press("p", [.command, .option], in: settings)
            } expect: {
                try s.requireMarkdownMode(mode, in: settings)
                try await s.requireMarkdownPage("#md-root p", holds: ruleText, in: settings)
            }
            await s.shot("rule-\(mode.rawValue)", of: settings)
        }

        try await s.step("Press ⌥⌘P for Editor") {
            try s.user.press("p", [.command, .option], in: settings)
        } expect: {
            try s.requireMarkdownMode(.editor, in: settings)
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.contains(ruleText), "the rule's text kept", got: editor.string)
        }
        await s.shot("rule-editor", of: settings)

        try await s.step("Click \(checkTitle) in the tree") {
            try s.user.press(try s.ui.accessibleButton(checkTitle, in: settings))
        } expect: {
            let editor = try codeEditor(in: settings, s: s)
            try s.check(editor.string.contains("swift test"), "the check's command", got: editor.string)
            try s.requireNoMarkdownSwitch(in: settings)
        }
        await s.shot("check-no-switch", of: settings)
    }

    /// A check with `block: once` in its file does not run and says why; clearing Block once takes the key out.
    private static func blockOnce(_ s: ScenarioContext, settings: NSWindow, folder: URL) async throws {
        let file = folder.appending(path: "\(setID)/\(check).md")
        let note = "Doesn’t run: Claude has no “Block once”."
        try await s.prepare("The file of \(checkTitle) has block: once, as an earlier Drakkar wrote it") {
            let text = try String(contentsOf: file, encoding: .utf8)
            try Data(text.replacing("kind: tool-check\n", with: "kind: tool-check\nblock: once\n").utf8).write(to: file)
        }
        try await s.step("Look at \(checkTitle)") {
        } expect: {
            _ = try blockOnceBox(in: settings, s: s)
            try s.check(s.ui.showsText(startingWith: note, in: settings), "why it doesn’t run", got: "no “\(note)”")
            let flow = try s.found(s.app.store.flows.flow(slug), "the flow \(slug)")
            let line = try line(check, flows: s.app.store.flows)
            try s.check(!flow.isActive(line), "\(checkTitle) not running", got: "running")
        }
        await s.shot("block-once", of: settings)

        try await s.step("Clear Block once") {
            try s.user.press(try blockOnceBox(in: settings, s: s))
        } expect: {
            let text = try String(contentsOf: file, encoding: .utf8)
            try s.check(!text.contains("block:"), "no block in \(relative(file))", got: text)
            try s.check(!s.ui.showsText(startingWith: note, in: settings), "the note gone", got: "still there")
            let left = s.ui.accessibleElements(in: settings).contains { $0.name == "Block once" }
            try s.check(!left, "no Block once in a check without it", got: "there is one")
        }
    }

    /// The Block once checkbox of the selected line.
    private static func blockOnceBox(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> AccessibleElement
    {
        try s.found(s.ui.accessibleElements(in: window).first { $0.name == "Block once" }, "the Block once checkbox")
    }

    /// Add to of a set's menu opens the kinds of + Add beside it, without Set; the rule picked there goes into the set.
    private static func addIntoSet(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Right-click \(setName) in the tree") {
            try s.user.showMenu(of: try rowMenu("Menu for \(setName)", in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("Add to \(setName)", in: settings)
        }

        var setsBefore = 0
        try await s.step("Choose Add to \(setName)") {
            setsBefore = s.ui.accessibleButtons("Set", in: settings).count
            try s.user.press(try s.ui.accessibleButton("Add to \(setName)", in: settings))
        } expect: {
            for item in ["Rule", "Rule when it fits", "Skill", "Role", "Hook"] {
                _ = try s.ui.accessibleButton(item, in: settings)
            }
            // A role's finish line lives in its role's set.
            let finish = "Command when it finishes"
            try s.check(s.ui.accessibleButtons(finish, in: settings).isEmpty, "no \(finish)", got: "there is one")
            // Sets hold no sets: no Set besides the line's field.
            try ScenarioCheckFailure.requireEqual(
                s.ui.accessibleButtons("Set", in: settings).count,
                setsBefore,
                "the buttons Set"
            )
        }
        await s.shot("set-add-submenu", of: settings)

        try await s.step("Choose Rule") {
            try s.user.press(try s.ui.accessibleButton("Rule", in: settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("Hook", in: settings).isEmpty, "the menu closed", got: "still open")
            let field = try s.ui.accessibleButton("Set", in: settings)
            try s.check(field.value == setName, "the new rule's Set: \(setName)", got: field.value ?? "")
        }
    }

    /// + Add with a set selected adds at the top level of the flow, as its head says.
    private static func addAtTop(_ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click \(setName) in the tree") {
            try s.user.press(try s.ui.accessibleButton(setName, in: settings))
        } expect: {
            try s.requireRow(setName, isLit: true, in: settings)
        }

        try await s.step("Click Add") {
            try s.user.press(try s.ui.accessibleButton("Add", in: settings))
        } expect: {
            let head = "ADD TO \(flowName.uppercased())"
            try s.check(s.ui.showsText(head, in: settings), "the head \(head)", got: "not there")
            _ = try s.ui.accessibleButton("Rule", in: settings)
            try s.check(s.ui.accessibleButtons("Set", in: settings).count == 1, "Set in the menu", got: "not there")
            _ = try s.ui.accessibleButton("Command when it finishes", in: settings)
        }
        await s.shot("add-menu-set-selected", of: settings)

        try await s.step("Choose Rule") {
            try s.user.press(try s.ui.accessibleButton("Rule", in: settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("Hook", in: settings).isEmpty, "the menu closed", got: "still open")
            let field = try s.ui.accessibleButton("Set", in: settings)
            try s.check(field.value == "None", "the new rule's Set: None", got: field.value ?? "")
        }
    }

    /// New flow in the flow menu: no dialog, the flow is there and shown.
    private static func newFlow(_ s: ScenarioContext, settings: NSWindow) async throws {
        let flows = s.app.store.flows
        try await s.step("Click the flow select") {
            try s.user.press(try s.ui.accessibleButton("Flow", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("New flow", in: settings)
        }

        try await s.step("Choose New flow") {
            try s.user.press(try s.ui.accessibleButton("New flow", in: settings))
        } expect: {
            try s.check(flows.flows.contains { $0.name == "New flow" }, "the flow New flow", got: "no such flow")
            let field = try s.ui.accessibleButton("Flow", in: settings)
            try s.check(field.value == "New flow", "New flow shown", got: field.value ?? "")
            try s.check(s.ui.accessibleButtons("Cancel", in: settings).isEmpty, "no dialog", got: "a dialog")
        }
        await s.shot("new-flow", of: settings)

        try await s.step("Click the flow select") {
            try s.user.press(try s.ui.accessibleButton("Flow", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Projects…", in: settings)
        }
        try await s.step("Choose Projects…") {
            try s.user.press(try s.ui.accessibleButton("Projects…", in: settings))
        } expect: {
            // A project's own flow adds to the default, never takes its place.
            let footnote = FlowsPage.projectsFootnote(isDefault: false)
            try s.check(footnote.hasPrefix("A project adds one flow to Default"), "the words", got: footnote)
            try s.check(
                s.ui.showsText(footnote, in: settings),
                "“\(footnote)”",
                got: s.ui.accessibilityDump(of: settings)
            )
        }
        await s.shot("projects-adds-to-default", of: settings)
    }

    private static let nameField = "New file name"

    /// The text field of the name, by its placeholder.
    private static func nameTextField(
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> NSTextField {
        let fields = s.ui.views(in: window).compactMap { $0 as? NSTextField }
        return try s.found(
            fields.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "name.md" },
            "the text field of the name"
        )
    }

    private static func requireNameField(in window: NSWindow, s: ScenarioContext) throws {
        let found = s.ui.accessibleElements(in: window).contains { $0.name == nameField }
        try s.check(found, "the field “\(nameField)”", got: s.ui.buttonSummary(in: window))
    }

    /// Fails unless a skill's form shows, with no text under it.
    private static func requireSkillForm(in window: NSWindow, s: ScenarioContext) throws {
        _ = try s.ui.accessibleButton("Set", in: window)
        try s.check(s.ui.showsText("Loads when", in: window), "the field Loads when", got: "not there")
        try s.requireNoMarkdownSwitch(in: window)
        let handles = s.ui.views(in: window).compactMap { $0 as? DividerHandle }
        try s.check(handles.isEmpty, "no border over a text", got: "\(handles.count)")
    }

    /// The middle of the border above a line's text, in the window.
    private static func edge(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSPoint {
        let edge = try s.found(
            s.ui.views(in: window).compactMap { $0 as? DividerHandle }.first,
            "the border above the text"
        )
        return edge.convert(NSPoint(x: edge.bounds.midX, y: edge.bounds.midY), to: nil)
    }

    /// The top of the About field under a line's name, in the window: the name's height puts it there.
    private static func aboutTop(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> CGFloat {
        let about = try s.found(
            s.ui.accessibleElements(in: window).first { $0.role == .textField && $0.name == "About" },
            "the About field"
        )
        let frame = try s.found(about.object.accessibilityFrame?(), "the frame of the About field")
        return window.convertFromScreen(frame).maxY
    }

    /// Fails unless the border stands at `height` in the window, give or take the rounding to pixels.
    private static func requireBorder(at height: CGFloat, in window: NSWindow, s: ScenarioContext) throws {
        let shown = try edge(in: window, s: s).y
        try s.check(abs(shown - height) <= 1, "the border at \(height)", got: "\(shown)")
    }

    /// The right-click area of the tree row labelled `label`.
    private static func rowMenu(
        _ label: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) -> FlowRowMenuView {
        let areas = s.ui.views(in: window).compactMap { $0 as? FlowRowMenuView }
        return try s.found(areas.first { $0.label == label }, "the row “\(label)”")
    }

    /// The editor of the right side, the largest text view of the page.
    private static func codeEditor(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSTextView {
        let editors = s.ui.views(in: window).compactMap { $0 as? NSTextView }
        let largest = editors.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        return try s.found(largest, "the editor")
    }

    private static let templateText = "## Features\n\n## Fixes\n"

    /// The flow on disk before Drakkar reads it: the set Review holding a rule in its folder, a check
    /// that runs a command at the root, and a skill folder with a template, as a user writes them by hand.
    private static func writeFlow(in folder: URL) throws {
        for sub in [setID, skill, "\(skill)/\(skillFolder)"] {
            try FileManager.default.createDirectory(
                at: folder.appending(path: sub, directoryHint: .isDirectory),
                withIntermediateDirectories: true
            )
        }
        let manifest = """
            {"lines": ["\(rule)", "\(check)", "\(skill)", "\(longCheck)"], "name": "\(flowName)",
             "sets": [{"about": "Checks before claude says done", "enabled": true, "id": "\(setID)", "name": "\(setName)"}]}

            """
        let ruleFile = """
            ---
            kind: rule
            title: Keep tidy
            enabled: true
            set: \(setID)
            ---

            Remove what you no longer use.

            """
        let checkFile = """
            ---
            kind: tool-check
            title: \(checkTitle)
            enabled: true
            about: Runs the tests after edits
            timing: after
            tools: Edit, Write
            action: command
            ---

            swift test

            """
        let longCheckFile = """
            ---
            kind: tool-check
            title: \(longCheckTitle)
            enabled: true
            timing: before
            tools: Edit, Write
            action: command
            ---

            \(longCommand)

            """
        let skillText = """
            ---
            kind: skill
            title: Notes
            enabled: true
            when: Writing release notes
            ---

            Fill the template.

            """
        try Data(manifest.utf8).write(to: folder.appending(path: FlowFile.manifestName))
        try Data(ruleFile.utf8).write(to: folder.appending(path: "\(setID)/\(rule).md"))
        try Data(checkFile.utf8).write(to: folder.appending(path: "\(check).md"))
        try Data(longCheckFile.utf8).write(to: folder.appending(path: "\(longCheck).md"))
        try Data(skillText.utf8).write(to: folder.appending(path: "\(skill)/\(FlowFile.skillFileName)"))
        try Data(templateText.utf8).write(to: folder.appending(path: "\(skill)/\(skillFile)"))
        try Data(folderFileText.utf8).write(to: folder.appending(path: "\(skill)/\(folderFile)"))
    }

    private static func strictFlow(_ flows: FlowsStore) throws(ScenarioCheckFailure) -> Flow {
        guard let flow = flows.flows.first(where: { $0.slug == slug }) else {
            throw ScenarioCheckFailure(
                expected: "the flow \(slug)",
                actual: "flows: \(flows.flows.map(\.slug).joined(separator: ", "))"
            )
        }
        return flow
    }

    private static func line(_ id: String, flows: FlowsStore) throws(ScenarioCheckFailure) -> FlowLine {
        let flow = try strictFlow(flows)
        guard let line = flow.line(id) else {
            throw ScenarioCheckFailure(
                expected: "the line \(id)",
                actual: "lines: \(flow.lines.map(\.id).joined(separator: ", "))"
            )
        }
        return line
    }

    /// The approval key of `line`, once `flow-approvals.json` on disk holds it.
    private static func requireApproval(of line: FlowLine, support: URL, s: ScenarioContext) throws -> String {
        let key = try s.found(
            FlowApprovals.key(for: line, inFlow: slug, loading: s.app.store.flows.loading),
            "an approval key for \(line.id)"
        )
        let approvals = FlowApprovals.read(folder: AppSupportFolder(url: support))
        try s.check(
            approvals.keys.contains(key),
            "\(FlowApprovals.fileName) to hold the approval of \(line.id)",
            got: "\(approvals.keys.count) other approvals"
        )
        return key
    }

    private static func requireFile(_ url: URL, s: ScenarioContext) throws {
        try s.check(s.disk.exists(url), "\(relative(url)) on disk", got: "no such file")
    }

    private static func requireNoFile(_ url: URL, s: ScenarioContext) throws {
        try s.check(!s.disk.exists(url), "no \(relative(url))", got: "it is still there")
    }

    /// `url` from `flows/` on, for a failure message.
    private static func relative(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard let range = path.range(of: "/flows/") else { return path }
        return "flows/" + path[range.upperBound...]
    }
}
#endif
